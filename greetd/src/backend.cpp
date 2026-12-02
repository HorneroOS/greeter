#include "backend.h"

#include "greetd_client.h"
#include "session_model.h"
#include "user_model.h"

#include <QCoreApplication>
#include <QDir>
#include <QEvent>
#include <QFile>
#include <QHostInfo>
#include <QKeyEvent>
#include <QTextStream>
#include <QTimer>
#include <QWindow>

namespace {
QString normalizePersonality(const QString &raw)
{
    const QString key = raw.trimmed().toLower();
    if (key == QLatin1String("cozy")
        || key == QLatin1String("signal")
        || key == QLatin1String("kawaii")
        || key == QLatin1String("quiet")
        || key == QLatin1String("neo")
        || key == QLatin1String("arcade"))
        return key;
    return QStringLiteral("cozy");
}

QString readPersonalityFromConfig(const QString &path)
{
    QFile file(path);
    if (!file.open(QIODevice::ReadOnly | QIODevice::Text))
        return {};
    QTextStream in(&file);
    while (!in.atEnd()) {
        const QString line = in.readLine().trimmed();
        if (line.isEmpty() || line.startsWith('#') || line.startsWith(';') || line.startsWith('['))
            continue;
        const int eq = line.indexOf('=');
        if (eq < 1)
            continue;
        if (line.left(eq).trimmed() == QLatin1String("personality")) {
            QString value = line.mid(eq + 1).trimmed();
            if (value.size() >= 2 && ((value.startsWith('"') && value.endsWith('"'))
                                      || (value.startsWith('\'') && value.endsWith('\'')))) {
                value = value.mid(1, value.size() - 2);
            }
            return value;
        }
    }
    return {};
}

QString loadPersonality()
{
    const QString envVal = qEnvironmentVariable("HORNERO_GREETER_PERSONALITY").trimmed();
    if (!envVal.isEmpty())
        return normalizePersonality(envVal);

    QStringList candidates;
    const QString customCfg = qEnvironmentVariable("HORNERO_GREETER_CONFIG").trimmed();
    if (!customCfg.isEmpty())
        candidates << customCfg;
    candidates << QStringLiteral("/etc/greetd/hornero-greeter.conf")
               << QStringLiteral("/etc/hornero/greeter.conf");
    for (const QString &path : candidates) {
        const QString raw = readPersonalityFromConfig(path).trimmed();
        if (!raw.isEmpty())
            return normalizePersonality(raw);
    }
    return QStringLiteral("cozy");
}

struct CapsLockProbe {
    bool found = false;
    bool active = false;
};

CapsLockProbe probeSysfsCapsLock()
{
    CapsLockProbe result;
    const QDir ledsDir(QStringLiteral("/sys/class/leds"));
    const QStringList entries = ledsDir.entryList({ QStringLiteral("*::capslock") }, QDir::Dirs | QDir::NoDotAndDotDot);
    for (const QString &entry : entries) {
        QFile f(ledsDir.filePath(entry + QStringLiteral("/brightness")));
        if (!f.open(QIODevice::ReadOnly | QIODevice::Text))
            continue;
        result.found = true;
        if (f.readAll().trimmed().toInt() > 0)
            result.active = true;
    }
    return result;
}
}

Backend::Backend(QObject *parent) : QObject(parent)
{
    m_personality = loadPersonality();
    m_capsLock = probeSysfsCapsLock().active;
    if (QCoreApplication::instance())
        QCoreApplication::instance()->installEventFilter(this);
    const QString last = loadLastUser();
    const auto users = discoverUsers();
    for (int i = 0; i < users.size(); ++i) {
        if (users[i].name == last)
            m_lastUserIndex = i;
        m_users.append(QVariantMap {
            { "name", users[i].name },
            { "realName", users[i].realName },
            { "home", users[i].home },
        });
    }

    const auto sessions = discoverSessions();
    for (const DesktopSession &s : sessions) {
        m_sessions.append(QVariantMap {
            { "id", s.id },
            { "name", s.name },
            { "comment", s.comment },
            { "type", s.type },
            { "exec", s.exec },
            { "desktopNames", s.desktopNames },
        });
    }

    m_client = new GreetdClient(this);
    connect(m_client, &GreetdClient::authMessage, this,
            [this](const QString &type, const QString &message) {
        if (type == "info" || type == "error") {
            // Informative messages still need an empty response, but the
            // person should get to read them first: show, then respond().
            m_info = message;
            emit messagesChanged();
        }
        m_promptKind = type;
        m_promptLabel = message;
        emit promptChanged();
    });
    connect(m_client, &GreetdClient::succeeded, this, [this] {
        if (m_cancelAckPending) {
            m_cancelAckPending = false;
            return;
        }
        if (m_state == "authenticating")
            startPendingSession();
        else if (m_state == "starting") {
            saveLastUser(m_pendingUser);
            resetPrompt();
            emit sessionStarted();
        }
    });
    connect(m_client, &GreetdClient::failed, this,
            [this](const QString &errorType, const QString &description) {
        if (m_cancelAckPending) {
            // Answer to our cleanup cancel: greetd's worker is gone,
            // so this is expected noise, not a user-facing failure.
            m_cancelAckPending = false;
            return;
        }
        const bool wasAuthenticating = (m_state == "authenticating");
        m_lastFailureWasAuth = (errorType == "auth_error");
        if (m_lastFailureWasAuth)
            ++m_attempts;
        m_error = description.isEmpty() ? errorType : description;
        resetPrompt();
        setState("idle");
        emit messagesChanged();
        // greetd keeps the failed session "under configuration" until
        // the greeter cancels it: a second create_session is rejected
        // with "a session is already being configured". Cancel now
        // (state is already idle, so the cancel acknowledgement cannot
        // be mistaken for an authentication success) so the next
        // begin() starts from a clean slate. Validated against real
        // greetd 0.10.3 on a seat.
        if (wasAuthenticating) {
            m_cancelAckPending = true;
            m_client->cancelSession();
        }
    });
    connect(m_client, &GreetdClient::transportError, this, [this](const QString &description) {
        m_error = description;
        resetPrompt();
        setState("disconnected");
        emit messagesChanged();
    });
}

QString Backend::hostname() const
{
    return QHostInfo::localHostName();
}

bool Backend::daemonConnected() const
{
    return m_client->isConnected();
}

void Backend::connectDaemon(const QString &socketPath)
{
    if (m_client->connectToDaemon(socketPath))
        setState("idle");
    else
        setState("disconnected");
}

void Backend::begin(const QString &username, int sessionIndex)
{
    if (m_state == "authenticating" || m_state == "starting")
        return;
    m_error.clear();
    m_info.clear();
    m_pendingUser = username;

    m_pendingCmd.clear();
    m_pendingEnv.clear();
    if (sessionIndex >= 0 && sessionIndex < m_sessions.size()) {
        const QVariantMap s = m_sessions[sessionIndex].toMap();
        m_pendingCmd = s.value("exec").toStringList();
        const QString type = s.value("type").toString();
        const QString desktop = s.value("desktopNames").toString().section(';', 0, 0);
        m_pendingEnv << "XDG_SESSION_TYPE=" + (type == "x" ? QStringLiteral("x11") : type);
        m_pendingEnv << "XDG_SESSION_DESKTOP=" + (desktop.isEmpty() ? s.value("id").toString() : desktop);
        m_pendingEnv << "DESKTOP_SESSION=" + s.value("id").toString();
        m_pendingEnv << "XDG_CURRENT_DESKTOP=" + (desktop.isEmpty() ? s.value("name").toString() : desktop);
    }
    setState("authenticating");
    emit messagesChanged();
    m_client->createSession(username);
}

void Backend::respond(const QString &text)
{
    if (m_promptKind == "none")
        return;
    const bool typed = (m_promptKind == "visible" || m_promptKind == "secret");
    m_client->postAuthMessageResponse(text, typed);
    // The next prompt, success or error arrives asynchronously.
    m_promptKind = "none";
    m_promptLabel.clear();
    m_info.clear();
    emit promptChanged();
    emit messagesChanged();
}

void Backend::cancel()
{
    if (m_state != "authenticating")
        return;
    // Mark the acknowledgement as expected so it cannot be mistaken
    // for an authentication success if the user retries quickly.
    m_cancelAckPending = true;
    m_client->cancelSession();
    resetPrompt();
    setState("idle");
}

void Backend::startPendingSession()
{
    if (m_pendingCmd.isEmpty()) {
        // No session entries on disk: this is a broken install, not a
        // login failure. Say so instead of starting nothing.
        m_error = "No sessions are installed on this system.";
        resetPrompt();
        setState("idle");
        emit messagesChanged();
        return;
    }
    setState("starting");
    m_client->startSession(m_pendingCmd, m_pendingEnv);
}

void Backend::resetPrompt()
{
    m_promptKind = "none";
    m_promptLabel.clear();
    emit promptChanged();
}

void Backend::setState(const QString &state)
{
    if (m_state == state)
        return;
    m_state = state;
    emit stateChanged();
}

void Backend::refreshCapsLock()
{
    const CapsLockProbe probe = probeSysfsCapsLock();
    if (!probe.found || probe.active == m_capsLock)
        return;
    m_capsLock = probe.active;
    emit capsLockChanged();
}

bool Backend::eventFilter(QObject *watched, QEvent *event)
{
    if (event->type() == QEvent::KeyPress) {
        auto *keyEvent = static_cast<QKeyEvent *>(event);
        if (keyEvent->key() == Qt::Key_CapsLock) {
            const CapsLockProbe probe = probeSysfsCapsLock();
            if (probe.found) {
                QTimer::singleShot(30, this, &Backend::refreshCapsLock);
            } else if (qobject_cast<QWindow *>(watched) && !keyEvent->isAutoRepeat()) {
                m_capsLock = !m_capsLock;
                emit capsLockChanged();
            }
        } else {
            refreshCapsLock();
        }
    } else if (event->type() == QEvent::KeyRelease
               || event->type() == QEvent::ApplicationActivate
               || event->type() == QEvent::FocusIn) {
        refreshCapsLock();
    }
    return QObject::eventFilter(watched, event);
}

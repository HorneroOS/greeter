#include "backend.h"

#include "greetd_client.h"
#include "session_model.h"
#include "user_model.h"

#include <QCoreApplication>
#include <QDir>
#include <QEvent>
#include <QFile>
#include <QHash>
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

QString normalizeColorScheme(const QString &raw)
{
    const QString key = raw.trimmed().toLower();
    if (key == QLatin1String("day") || key == QLatin1String("night"))
        return key;
    return QStringLiteral("auto");
}

QString normalizeLanguage(const QString &raw)
{
    const QString key = raw.trimmed().toLower();
    if (key == QLatin1String("en") || key == QLatin1String("es"))
        return key;
    return QStringLiteral("auto");
}

bool parseBool(const QString &raw, bool fallback = false)
{
    const QString key = raw.trimmed().toLower();
    if (key == QLatin1String("true") || key == QLatin1String("1") || key == QLatin1String("yes"))
        return true;
    if (key == QLatin1String("false") || key == QLatin1String("0") || key == QLatin1String("no"))
        return false;
    return fallback;
}

QHash<QString, QString> readConfigFile(const QString &path)
{
    QHash<QString, QString> values;
    QFile file(path);
    if (!file.open(QIODevice::ReadOnly | QIODevice::Text))
        return values;
    QTextStream in(&file);
    while (!in.atEnd()) {
        const QString line = in.readLine().trimmed();
        if (line.isEmpty() || line.startsWith('#') || line.startsWith(';') || line.startsWith('['))
            continue;
        const int eq = line.indexOf('=');
        if (eq < 1)
            continue;
        const QString key = line.left(eq).trimmed();
        QString value = line.mid(eq + 1).trimmed();
        if (value.size() >= 2 && ((value.startsWith('"') && value.endsWith('"'))
                                  || (value.startsWith('\'') && value.endsWith('\'')))) {
            value = value.mid(1, value.size() - 2);
        }
        if (!key.isEmpty() && !values.contains(key))
            values.insert(key, value);
    }
    return values;
}

struct GreeterSettings {
    QString personality = QStringLiteral("cozy");
    bool reducedMotion = false;
    bool highContrast = false;
    bool largeText = false;
    QString colorScheme = QStringLiteral("auto");
    QString language = QStringLiteral("auto");
    bool confirmPower = true;
};

QString pickSetting(const char *envName, const QList<QHash<QString, QString>> &configs, const QString &key)
{
    const QString envVal = qEnvironmentVariable(envName).trimmed();
    if (!envVal.isEmpty())
        return envVal;
    for (const auto &cfg : configs) {
        const QString raw = cfg.value(key).trimmed();
        if (!raw.isEmpty())
            return raw;
    }
    return {};
}

GreeterSettings loadGreeterSettings()
{
    QStringList candidates;
    const QString customCfg = qEnvironmentVariable("HORNERO_GREETER_CONFIG").trimmed();
    if (!customCfg.isEmpty())
        candidates << customCfg;
    candidates << QStringLiteral("/etc/greetd/hornero-greeter.conf")
               << QStringLiteral("/etc/hornero/greeter.conf");

    QList<QHash<QString, QString>> configs;
    for (const QString &path : candidates)
        configs.append(readConfigFile(path));

    GreeterSettings out;
    const QString pers = pickSetting("HORNERO_GREETER_PERSONALITY", configs, QStringLiteral("personality"));
    if (!pers.isEmpty())
        out.personality = normalizePersonality(pers);

    const QString rm = pickSetting("HORNERO_GREETER_REDUCED_MOTION", configs, QStringLiteral("reducedMotion"));
    if (!rm.isEmpty())
        out.reducedMotion = parseBool(rm, false);

    const QString hc = pickSetting("HORNERO_GREETER_HIGH_CONTRAST", configs, QStringLiteral("highContrast"));
    if (!hc.isEmpty())
        out.highContrast = parseBool(hc, false);

    const QString lt = pickSetting("HORNERO_GREETER_LARGE_TEXT", configs, QStringLiteral("largeText"));
    if (!lt.isEmpty())
        out.largeText = parseBool(lt, false);

    const QString cs = pickSetting("HORNERO_GREETER_COLOR_SCHEME", configs, QStringLiteral("colorScheme"));
    if (!cs.isEmpty())
        out.colorScheme = normalizeColorScheme(cs);

    const QString lang = pickSetting("HORNERO_GREETER_LANGUAGE", configs, QStringLiteral("language"));
    if (!lang.isEmpty())
        out.language = normalizeLanguage(lang);

    const QString cp = pickSetting("HORNERO_GREETER_CONFIRM_POWER", configs, QStringLiteral("confirmPower"));
    if (!cp.isEmpty())
        out.confirmPower = parseBool(cp, true);

    return out;
}

QString detectKeyboardLayout()
{
    const QString envLayout = qEnvironmentVariable("XKB_DEFAULT_LAYOUT").trimmed();
    if (!envLayout.isEmpty())
        return envLayout.section(',', 0, 0).trimmed();

    const QHash<QString, QString> vconsole = readConfigFile(QStringLiteral("/etc/vconsole.conf"));
    const QString xkb = vconsole.value(QStringLiteral("XKBLAYOUT")).trimmed();
    if (!xkb.isEmpty())
        return xkb.section(',', 0, 0).trimmed();

    const QString keymap = vconsole.value(QStringLiteral("KEYMAP")).trimmed();
    if (!keymap.isEmpty())
        return keymap;

    return {};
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
    const GreeterSettings settings = loadGreeterSettings();
    m_personality = settings.personality;
    m_reducedMotion = settings.reducedMotion;
    m_highContrast = settings.highContrast;
    m_largeText = settings.largeText;
    m_colorScheme = settings.colorScheme;
    m_language = settings.language;
    m_confirmPower = settings.confirmPower;
    m_keyboardLayout = detectKeyboardLayout();
    m_previousSessionCrashed = !consumeRecentSessionCrash(15).isEmpty();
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

    const QString lastSession = loadLastSession();
    const auto sessions = discoverSessions();
    for (int i = 0; i < sessions.size(); ++i) {
        const DesktopSession &s = sessions[i];
        if (!lastSession.isEmpty() && s.id == lastSession)
            m_lastSessionIndex = i;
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
            saveLastSession(m_pendingSessionId);
            recordSessionLaunch(m_pendingSessionId);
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
    m_previousSessionCrashed = false;
    m_pendingUser = username;
    m_pendingSessionId.clear();

    m_pendingCmd.clear();
    m_pendingEnv.clear();
    if (sessionIndex >= 0 && sessionIndex < m_sessions.size()) {
        const QVariantMap s = m_sessions[sessionIndex].toMap();
        m_pendingSessionId = s.value("id").toString();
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

void Backend::dismissCrashNotice()
{
    if (!m_previousSessionCrashed)
        return;
    m_previousSessionCrashed = false;
    emit messagesChanged();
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

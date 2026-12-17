// Hornero greetd greeter (Qt6) on Hornero Signal (RFC 0001).
//
// The same instrument panel as the SDDM theme in this repository — the
// centred clock, user accounts as channels, one sign-in module — wired
// to greetd instead of SDDM. Unlike SDDM's one-shot login(user, pass),
// greetd drives a PAM conversation: the daemon may ask several
// questions (visible, secret) and post notices (info, error). This UI
// therefore renders whichever prompt the backend reports, one at a
// time, and only starts the chosen session after the daemon says the
// conversation succeeded.
//
// Colour, type and copy come from Signal.js / Strings.js, embedded
// verbatim from ../components so both greeters share one source.

import QtQuick
import QtQuick.Window
import "Signal.js" as Signal
import "Strings.js" as Strings

Window {
    id: root
    visible: true
    visibility: Window.FullScreen
    width: 1920
    height: 1080
    color: sig.ground
    title: "HorneroOS"

    property bool highContrast: backend.highContrast
    property bool largeText: backend.largeText
    property bool reducedMotion: backend.reducedMotion
    readonly property real accessibilityScale: largeText ? 1.5 : 1.0
    readonly property bool light: Signal.isLight(backend.colorScheme || "auto", Qt.styleHints.colorScheme)
    readonly property var sig: Signal.palette(highContrast, light)
    readonly property string personalityId: Signal.normalizePersonality(backend.personality || "cozy")
    readonly property var personality: Signal.personality(personalityId)
    readonly property var personalityRadii: Signal.radii(personalityId)
    readonly property int personalityBorderWidth: Signal.borderWidth(personalityId, highContrast)
    readonly property color personalityBorderColor: Signal.borderColor(sig, personalityId, highContrast)
    readonly property var horizonWash: Signal.horizonWash(sig, personalityId, highContrast, light)
    readonly property string lang: Strings.pick(backend.language || "auto", Qt.locale().name)
    readonly property var loc: Strings.pick("auto", Qt.locale().name) === lang ? Qt.locale() : Qt.locale(lang === "es" ? "es_AR" : "en_US")
    readonly property real unit: Math.max(0.72, Math.min(2.0, Math.min(width / 1920, height / 1080)))
    readonly property real typeUnit: Math.max(1.0, unit)
    readonly property real s: typeUnit * accessibilityScale
    readonly property real margin: Math.round(40 * unit)
    property bool armed: root.reducedMotion

    property date now: new Date()
    property int channel: backend.lastUserIndex
    property bool otherSelected: backend.users.length === 0
    property int sessionIndex: defaultSessionIndex()
    property string pendingPower: ""
    property var prePowerFocus: null
    property string pendingTypedText: ""
    property string localError: ""
    property bool revealSecret: false

    ListModel {
        id: sessionChoices
    }

    function isSessionExperimental(session) {
        if (!session)
            return false;
        return /experimental/i.test(session.name || "") || /experimental/i.test(session.id || "") || /experimental/i.test(session.comment || "");
    }

    function defaultSessionIndex() {
        if (backend.lastSessionIndex >= 0 && backend.lastSessionIndex < backend.sessions.length)
            return backend.lastSessionIndex;
        for (var i = 0; i < backend.sessions.length; ++i) {
            if (!isSessionExperimental(backend.sessions[i]))
                return i;
        }
        return 0;
    }

    function rebuildSessionChoices() {
        sessionChoices.clear();
        for (var i = 0; i < backend.sessions.length; ++i) {
            var entry = backend.sessions[i];
            sessionChoices.append({
                "name": entry.name || "",
                "experimental": isSessionExperimental(entry)
            });
        }
        root.sessionIndex = defaultSessionIndex();
    }

    readonly property var currentUser: (otherSelected || channel >= backend.users.length) ? null : backend.users[channel]
    readonly property string currentUserName: otherSelected ? usernameField.text.trim() : (currentUser ? currentUser.name : "")
    readonly property string currentUserLabel: otherSelected ? usernameField.text.trim() : (currentUser ? (currentUser.realName !== "" ? currentUser.realName : currentUser.name) : "")
    readonly property var currentSession: (sessionIndex >= 0 && sessionIndex < backend.sessions.length) ? backend.sessions[sessionIndex] : null
    readonly property bool currentSessionExperimental: isSessionExperimental(currentSession)
    readonly property bool busy: backend.state === "authenticating" || backend.state === "starting"
    readonly property bool prompting: backend.promptKind !== "none"
    readonly property bool noSessions: backend.sessions.length === 0
    readonly property bool statusIsAlert: !backend.daemonConnected || noSessions || backend.errorMessage !== "" || localError !== "" || backend.previousSessionCrashed
    readonly property bool statusIsBusy: !statusIsAlert && backend.state === "starting"
    readonly property bool statusIsInfo: !statusIsAlert && !statusIsBusy && backend.infoMessage !== ""
    readonly property bool statusIsCaps: !statusIsAlert && !statusIsBusy && !statusIsInfo && backend.capsLock

    function tr(key) {
        return Strings.t(lang, key);
    }

    function greeting() {
        return tr("greeting." + Strings.daypart(now.getHours()));
    }

    function statusText() {
        if (!backend.daemonConnected)
            return tr("daemonDown");
        if (noSessions)
            return tr("noSessions");
        if (localError !== "")
            return localError;
        if (backend.errorMessage !== "") {
            // Only a genuine auth failure gets the friendly retry copy;
            // protocol/daemon errors must surface their own description
            // (masking them once hid "a session is already being
            // configured" behind the wrong-password text).
            if (backend.lastFailureWasAuth && backend.failedAttempts > 1)
                return tr("loginFailedCount").arg(backend.failedAttempts);
            if (backend.lastFailureWasAuth && backend.failedAttempts === 1)
                return tr("loginFailed");
            return backend.errorMessage;
        }
        if (backend.previousSessionCrashed)
            return tr("sessionExitedQuickly");
        if (backend.state === "starting")
            return tr("started");
        if (backend.infoMessage !== "")
            return backend.infoMessage;
        if (backend.capsLock)
            return tr("capsLock");
        return "";
    }

    function primaryAction() {
        if (pendingPower !== "")
            return;
        if (prompting) {
            var answer = promptField.visible ? promptField.text : "";
            promptField.text = "";
            revealSecret = false;
            backend.respond(answer);
            return;
        }
        if (busy || noSessions)
            return;
        if (currentUserName === "") {
            localError = tr("noUser");
            usernameField.forceActiveFocus();
            return;
        }
        localError = "";
        backend.begin(currentUserName, sessionIndex);
    }

    function requestPower(kind) {
        if (!backend.confirmPower) {
            runPower(kind);
            return;
        }
        prePowerFocus = root.activeFocusItem;
        pendingPower = kind;
        confirmCancel.forceActiveFocus();
    }

    function cancelPower() {
        var target = prePowerFocus;
        prePowerFocus = null;
        pendingPower = "";
        if (target && target.visible && target.enabled)
            target.forceActiveFocus();
        else
            focusPromptStart();
    }

    function runPower(kind) {
        if (kind === "suspend")
            power.suspend();
        else if (kind === "restart")
            power.reboot();
        else if (kind === "shutdown")
            power.powerOff();
        pendingPower = "";
    }

    function focusChain() {
        var items = [];
        for (var i = 0; i < channelRepeater.count; ++i) {
            var ch = channelRepeater.itemAt(i);
            if (ch && ch.visible && ch.enabled)
                items.push(ch);
        }
        if (otherChannel.visible && otherChannel.enabled)
            items.push(otherChannel);
        if (usernameBox.visible && usernameField.enabled)
            items.push(usernameField);
        if (promptBox.visible && promptField.enabled)
            items.push(promptField);
        if (sessionSelector.visible && sessionSelector.enabled)
            items.push(sessionSelector);
        if (loginButton.visible && loginButton.enabled)
            items.push(loginButton);
        if (cancelButton.visible && cancelButton.enabled)
            items.push(cancelButton);
        for (var j = 0; j < powerRepeater.count; ++j) {
            var pb = powerRepeater.itemAt(j);
            if (pb && pb.visible && pb.enabled)
                items.push(pb);
        }
        return items;
    }

    function moveFocus(current, backwards) {
        if (pendingPower !== "") {
            if (current === confirmCancel)
                confirmAction.forceActiveFocus();
            else
                confirmCancel.forceActiveFocus();
            return;
        }
        var chain = focusChain();
        if (chain.length === 0)
            return;
        var idx = chain.indexOf(current);
        var next = idx < 0 ? 0 : (idx + (backwards ? -1 : 1) + chain.length) % chain.length;
        chain[next].forceActiveFocus();
    }

    function routeFirstKeystroke(text) {
        if (text === "" || text.charCodeAt(0) < 32 || pendingPower !== "")
            return false;
        if (prompting && promptField.visible) {
            promptField.text += text;
            promptField.forceActiveFocus();
            return true;
        }
        if (otherSelected) {
            usernameField.text += text;
            usernameField.forceActiveFocus();
            return true;
        }
        if (busy && !prompting && backend.daemonConnected) {
            pendingTypedText += text;
            return true;
        }
        if (!busy && !noSessions && backend.daemonConnected && currentUserName !== "") {
            pendingTypedText += text;
            backend.begin(currentUserName, sessionIndex);
            return true;
        }
        return false;
    }

    function focusPromptStart() {
        if (pendingPower !== "") {
            confirmCancel.forceActiveFocus();
            return;
        }
        if (prompting && promptField.visible) {
            promptField.forceActiveFocus();
            return;
        }
        if (otherSelected && usernameField.text === "") {
            usernameField.forceActiveFocus();
            return;
        }
        if (!busy && !noSessions && backend.daemonConnected && currentUserName !== "") {
            loginButton.forceActiveFocus();
            return;
        }
        surface.forceActiveFocus();
    }

    function seedFor(text) {
        var h = 2166136261;
        for (var i = 0; i < text.length; i++) {
            h ^= text.charCodeAt(i);
            h = Math.imul(h, 16777619) >>> 0;
        }
        return h;
    }

    Timer {
        interval: 1000
        running: true
        repeat: true
        onTriggered: {
            root.now = new Date();
            backend.refreshCapsLock();
        }
    }

    Connections {
        target: backend
        function onPromptChanged() {
            root.revealSecret = false;
            if (root.prompting && promptField.visible) {
                if (root.pendingTypedText !== "") {
                    promptField.text += root.pendingTypedText;
                    root.pendingTypedText = "";
                }
                promptField.forceActiveFocus();
            }
        }
        function onMessagesChanged() {
            if (!root.busy && backend.errorMessage !== "") {
                root.pendingTypedText = "";
                root.focusPromptStart();
            }
        }
    }

    HorizonField {
        id: field
        anchors.fill: parent
        sig: root.sig
        highContrast: root.highContrast
        reducedMotion: root.reducedMotion
        ambient: !root.reducedMotion
        seed: root.seedFor((backend.hostname !== "" ? backend.hostname : "HorneroOS") + "/" + Qt.formatDate(new Date(), "yyyy-MM-dd"))
    }

    // Personality horizon warmth/glow wash (static, off in High Contrast).
    Rectangle {
        id: horizonGlowWash
        anchors.fill: parent
        visible: !root.highContrast && root.horizonWash.active
        Accessible.ignored: true
        gradient: Gradient {
            GradientStop {
                position: 0.0
                color: root.horizonWash.top
            }
            GradientStop {
                position: 0.72
                color: root.horizonWash.bottom
            }
            GradientStop {
                position: 1.0
                color: Signal.alpha(root.sig.ground, 0)
            }
        }
    }

    Item {
        id: surface
        anchors.fill: parent
        focus: true

        Keys.onPressed: function (event) {
            if (event.key === Qt.Key_Backspace && root.busy && !root.prompting && root.pendingTypedText.length > 0) {
                root.pendingTypedText = root.pendingTypedText.slice(0, -1);
                event.accepted = true;
                return;
            }
            if (event.modifiers === Qt.NoModifier || event.modifiers === Qt.ShiftModifier) {
                if (root.routeFirstKeystroke(event.text))
                    event.accepted = true;
            }
        }

        // ── Top rail: station ident + power ─────────────────────────────────
        Row {
            id: identRow
            anchors {
                top: parent.top
                left: parent.left
                right: powerRow.left
            }
            anchors.topMargin: root.margin
            anchors.leftMargin: root.margin
            anchors.rightMargin: 16 * s
            spacing: 12 * s
            clip: true

            Text {
                id: brandTitle
                text: "HorneroOS"
                color: sig.ink
                font {
                    family: Signal.FONT_DISPLAY
                    pixelSize: 20 * s
                    weight: Font.Medium
                }
            }
            Text {
                text: backend.hostname
                color: sig.inkMuted
                anchors.baseline: brandTitle.baseline
                width: Math.min(implicitWidth, Math.max(0, identRow.width - x))
                elide: Text.ElideRight
                font {
                    family: Signal.FONT_MONO
                    pixelSize: 12 * s
                }
            }
        }

        Row {
            id: powerRow
            anchors {
                top: parent.top
                right: parent.right
            }
            anchors.margins: root.margin
            spacing: 8 * s

            Rectangle {
                id: layoutBadge
                visible: backend.keyboardLayout !== ""
                width: layoutBadgeRow.implicitWidth + 16 * s
                height: 32 * s
                radius: root.personalityRadii.small
                color: "transparent"
                border {
                    color: root.personalityBorderColor
                    width: root.personalityBorderWidth
                }
                Accessible.role: Accessible.StaticText
                Accessible.name: root.tr("a11y.layout") + ": " + backend.keyboardLayout.toUpperCase()
                Row {
                    id: layoutBadgeRow
                    anchors.centerIn: parent
                    spacing: 6 * s
                    Glyph {
                        anchors.verticalCenter: parent.verticalCenter
                        name: "keyboard"
                        size: 14 * s
                        color: sig.inkMuted
                    }
                    Text {
                        anchors.verticalCenter: parent.verticalCenter
                        text: backend.keyboardLayout.toUpperCase()
                        color: sig.inkMuted
                        font {
                            family: Signal.FONT_MONO
                            pixelSize: 12 * s
                            letterSpacing: 0.8
                        }
                    }
                }
            }

            Repeater {
                id: powerRepeater
                model: [
                    {
                        "kind": "suspend",
                        "label": root.tr("suspend"),
                        "a11y": root.tr("a11y.suspend"),
                        "can": power.canSuspend
                    },
                    {
                        "kind": "restart",
                        "label": root.tr("restart"),
                        "a11y": root.tr("a11y.restart"),
                        "can": power.canReboot
                    },
                    {
                        "kind": "shutdown",
                        "label": root.tr("shutdown"),
                        "a11y": root.tr("a11y.shutdown"),
                        "can": power.canPowerOff
                    }
                ]
                delegate: Rectangle {
                    id: powerBtn
                    visible: modelData.can
                    width: label.implicitWidth + 24 * s
                    height: 32 * s
                    radius: root.personalityRadii.small
                    color: powerMouse.pressed ? sig.lifted : (powerMouse.containsMouse ? sig.raised : "transparent")
                    border {
                        color: activeFocus ? sig.focus : root.personalityBorderColor
                        width: activeFocus ? 2 : root.personalityBorderWidth
                    }
                    Behavior on color {
                        ColorAnimation {
                            duration: Signal.fadeDuration("quick", root.reducedMotion, root.personalityId)
                        }
                    }
                    activeFocusOnTab: true
                    Accessible.role: Accessible.Button
                    Accessible.name: modelData.a11y
                    Accessible.onPressAction: root.requestPower(modelData.kind)
                    Keys.onTabPressed: function (event) {
                        root.moveFocus(powerBtn, false);
                        event.accepted = true;
                    }
                    Keys.onBacktabPressed: function (event) {
                        root.moveFocus(powerBtn, true);
                        event.accepted = true;
                    }
                    Keys.onReturnPressed: function (event) {
                        root.requestPower(modelData.kind);
                        event.accepted = true;
                    }
                    Keys.onEnterPressed: function (event) {
                        root.requestPower(modelData.kind);
                        event.accepted = true;
                    }
                    Keys.onSpacePressed: function (event) {
                        root.requestPower(modelData.kind);
                        event.accepted = true;
                    }
                    Text {
                        id: label
                        anchors.centerIn: parent
                        text: modelData.label
                        color: powerBtn.activeFocus || powerMouse.containsMouse ? sig.ink : sig.inkMuted
                        font {
                            family: Signal.FONT_SANS
                            pixelSize: 12 * s
                        }
                    }
                    MouseArea {
                        id: powerMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: root.requestPower(modelData.kind)
                    }
                }
            }
        }

        // ── Clock block & sign-in module (stacked or split on compact screens) ──
        readonly property real railHeight: root.margin + 36 * root.s
        readonly property real bottomRailHeight: root.margin + 18 * root.s
        readonly property real stackGap: Math.round(24 * root.unit)
        readonly property real availableHeight: height - railHeight - bottomRailHeight - 2 * Math.round(12 * root.unit)
        readonly property real maxSplitClockWidth: Math.round(width * 0.42)
        readonly property bool split: clockBlock.height + stackGap + signInCard.height > availableHeight
        readonly property real stackTop: railHeight + Math.round(12 * root.unit) + Math.max(0, (availableHeight - clockBlock.height - stackGap - signInCard.height) / 2)

        Item {
            id: clockBlock

            readonly property real cs: root.typeUnit * Math.min(root.accessibilityScale, 1.25)
            readonly property string timeText: now.toLocaleTimeString(loc, "HH:mm")

            width: surface.split ? Math.min(surface.maxSplitClockWidth, Math.max(clockColumn.implicitWidth, Math.round(320 * root.unit))) : Math.max(clockColumn.implicitWidth, Math.round(380 * root.unit))
            height: clockColumn.implicitHeight
            x: surface.split ? root.margin : Math.round((surface.width - width) / 2)
            y: surface.split ? Math.round(surface.railHeight + (surface.height - surface.railHeight - surface.bottomRailHeight - height) / 2) : surface.stackTop

            Column {
                id: clockColumn
                anchors.horizontalCenter: surface.split ? undefined : parent.horizontalCenter
                spacing: Math.round(12 * clockBlock.cs)

                Item {
                    id: clockBox
                    anchors.horizontalCenter: surface.split ? undefined : parent.horizontalCenter
                    implicitWidth: clockText.implicitWidth
                    implicitHeight: clockText.implicitHeight
                    width: implicitWidth
                    height: implicitHeight

                    Item {
                        width: root.armed ? clockBox.width : 0
                        height: clockBox.height
                        clip: true

                        Behavior on width {
                            NumberAnimation {
                                duration: Signal.duration("scan", root.reducedMotion, root.personalityId)
                                easing.type: Easing.BezierSpline
                                easing.bezierCurve: Signal.CURVE.sweep
                            }
                        }

                        Text {
                            id: clockText
                            text: clockBlock.timeText
                            color: sig.ink
                            font {
                                family: Signal.FONT_DISPLAY
                                pixelSize: Math.round(96 * root.unit * Math.min(root.accessibilityScale, 1.25))
                                weight: Font.Medium
                                features: {
                                    "tnum": 1
                                }
                            }
                        }
                    }
                }
                Rectangle {
                    anchors.horizontalCenter: surface.split ? undefined : parent.horizontalCenter
                    width: Math.round(56 * clockBlock.cs)
                    height: 2
                    color: sig.signal
                }
                Text {
                    anchors.horizontalCenter: surface.split ? undefined : parent.horizontalCenter
                    width: surface.split ? Math.min(implicitWidth, surface.maxSplitClockWidth) : implicitWidth
                    wrapMode: surface.split ? Text.WordWrap : Text.NoWrap
                    text: now.toLocaleDateString(loc, "dddd d MMMM").toUpperCase()
                    color: sig.inkMuted
                    font {
                        family: Signal.FONT_MONO
                        pixelSize: 12 * clockBlock.cs
                        letterSpacing: 2
                    }
                }
                Text {
                    anchors.horizontalCenter: surface.split ? undefined : parent.horizontalCenter
                    width: surface.split ? Math.min(implicitWidth, surface.maxSplitClockWidth) : implicitWidth
                    wrapMode: surface.split ? Text.WordWrap : Text.NoWrap
                    text: greeting()
                    color: sig.inkMuted
                    font {
                        family: Signal.FONT_SANS
                        pixelSize: 15 * clockBlock.cs
                    }
                }
            }
        }

        // Sign-in module.
        Rectangle {
            id: signInCard

            readonly property bool compact: surface.availableHeight < Math.round(470 * root.s)
            readonly property real cardPad: Math.round((compact ? 12 : 18) * root.s)
            readonly property real maxCardWidth: surface.split ? Math.max(300, surface.width - 2 * root.margin - clockBlock.width - surface.stackGap) : surface.width - 2 * root.margin
            readonly property real maxCardHeight: Math.max(220, surface.height - surface.railHeight - surface.bottomRailHeight - 2 * Math.round(10 * root.unit))
            readonly property real restY: surface.split ? Math.max(surface.railHeight + Math.round(6 * root.unit), Math.round(surface.railHeight + (surface.height - surface.railHeight - surface.bottomRailHeight - height) / 2)) : surface.stackTop + clockBlock.height + surface.stackGap

            width: Math.round(Math.min(440 * root.typeUnit * (root.largeText ? 1.25 : 1), maxCardWidth))
            height: Math.min(module.implicitHeight + 2 * cardPad, maxCardHeight)
            x: surface.split ? surface.width - root.margin - width : Math.round((surface.width - width) / 2)
            y: restY + (root.armed ? 0 : 6)
            opacity: root.armed ? 1 : 0
            color: sig.panel
            radius: root.personalityRadii.normal
            border {
                color: root.personalityBorderColor
                width: root.personalityBorderWidth
            }

            Behavior on y {
                NumberAnimation {
                    duration: Signal.duration("long", root.reducedMotion, root.personalityId)
                    easing.type: Easing.BezierSpline
                    easing.bezierCurve: Signal.curve("enter", root.reducedMotion, root.personalityId)
                }
            }
            Behavior on opacity {
                NumberAnimation {
                    duration: Signal.fadeDuration("medium", root.reducedMotion, root.personalityId)
                    easing.type: Easing.BezierSpline
                    easing.bezierCurve: Signal.curve("enter", root.reducedMotion, root.personalityId)
                }
            }

            Flickable {
                anchors.fill: parent
                anchors.margins: signInCard.cardPad
                contentWidth: width
                contentHeight: module.implicitHeight
                interactive: contentHeight > height
                clip: contentHeight > height
                boundsBehavior: Flickable.StopAtBounds

                Column {
                    id: module
                    width: parent.width
                    spacing: Math.round((signInCard.compact ? 8 : 12) * s)

                    Text {
                        text: busy && currentUserLabel !== "" ? tr("authFor").arg(currentUserLabel) : tr("eyebrow.signIn")
                        color: sig.inkMuted
                        font {
                            family: Signal.FONT_MONO
                            pixelSize: 11 * s
                            letterSpacing: 2
                        }
                    }

                    // User channels (hidden while a conversation runs).
                    Flow {
                        id: channelFlow
                        visible: !busy && backend.users.length > 0
                        width: parent.width
                        spacing: 8 * s
                        Repeater {
                            id: channelRepeater
                            model: backend.users
                            delegate: Rectangle {
                                id: chBtn
                                readonly property bool tuned: !otherSelected && root.channel === index
                                width: Math.min(channelFlow.width, Math.max(84 * s, chLabel.implicitWidth + 28 * s))
                                height: 44 * s
                                radius: root.personalityRadii.small
                                color: tuned ? sig.signalWell : (chMouse.containsMouse ? sig.lifted : sig.raised)
                                border {
                                    color: activeFocus ? sig.focus : (tuned ? sig.signal : root.personalityBorderColor)
                                    width: activeFocus ? 2 : root.personalityBorderWidth
                                }
                                Behavior on color {
                                    ColorAnimation {
                                        duration: Signal.fadeDuration("quick", root.reducedMotion, root.personalityId)
                                    }
                                }
                                activeFocusOnTab: true
                                Accessible.role: Accessible.Button
                                Accessible.name: chLabel.text
                                Accessible.onPressAction: {
                                    root.otherSelected = false;
                                    root.localError = "";
                                    root.channel = index;
                                }
                                Keys.onTabPressed: function (event) {
                                    root.moveFocus(chBtn, false);
                                    event.accepted = true;
                                }
                                Keys.onBacktabPressed: function (event) {
                                    root.moveFocus(chBtn, true);
                                    event.accepted = true;
                                }
                                Keys.onReturnPressed: function (event) {
                                    root.otherSelected = false;
                                    root.localError = "";
                                    root.channel = index;
                                    event.accepted = true;
                                }
                                Keys.onEnterPressed: function (event) {
                                    root.otherSelected = false;
                                    root.localError = "";
                                    root.channel = index;
                                    event.accepted = true;
                                }
                                Keys.onSpacePressed: function (event) {
                                    root.otherSelected = false;
                                    root.localError = "";
                                    root.channel = index;
                                    event.accepted = true;
                                }
                                Keys.onPressed: function (event) {
                                    if (event.modifiers === Qt.NoModifier || event.modifiers === Qt.ShiftModifier) {
                                        if (root.routeFirstKeystroke(event.text))
                                            event.accepted = true;
                                    }
                                }
                                Column {
                                    anchors.centerIn: parent
                                    width: chBtn.width - 16 * s
                                    Text {
                                        anchors.horizontalCenter: parent.horizontalCenter
                                        text: tr("channel") + " " + String(index + 1).padStart(2, "0")
                                        color: tuned ? sig.onSignalWell : sig.inkMuted
                                        font {
                                            family: Signal.FONT_MONO
                                            pixelSize: 9 * s
                                        }
                                    }
                                    Text {
                                        id: chLabel
                                        anchors.horizontalCenter: parent.horizontalCenter
                                        width: Math.min(implicitWidth, parent.width)
                                        elide: Text.ElideRight
                                        text: modelData.realName !== "" ? modelData.realName : modelData.name
                                        color: tuned ? sig.onSignalWell : sig.ink
                                        font {
                                            family: Signal.FONT_SANS
                                            pixelSize: 13 * s
                                        }
                                    }
                                }
                                MouseArea {
                                    id: chMouse
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: {
                                        root.otherSelected = false;
                                        root.localError = "";
                                        root.channel = index;
                                    }
                                }
                            }
                        }
                        Rectangle {
                            id: otherChannel
                            width: Math.min(channelFlow.width, otherLabel.implicitWidth + 28 * s)
                            height: 44 * s
                            radius: root.personalityRadii.small
                            color: otherSelected ? sig.signalWell : (otherMouse.containsMouse ? sig.lifted : sig.raised)
                            border {
                                color: activeFocus ? sig.focus : (otherSelected ? sig.signal : root.personalityBorderColor)
                                width: activeFocus ? 2 : root.personalityBorderWidth
                            }
                            Behavior on color {
                                ColorAnimation {
                                    duration: Signal.fadeDuration("quick", root.reducedMotion, root.personalityId)
                                }
                            }
                            activeFocusOnTab: true
                            Accessible.role: Accessible.Button
                            Accessible.name: tr("channel.other")
                            Accessible.onPressAction: {
                                root.otherSelected = true;
                                root.localError = "";
                                usernameField.forceActiveFocus();
                            }
                            Keys.onTabPressed: function (event) {
                                root.moveFocus(otherChannel, false);
                                event.accepted = true;
                            }
                            Keys.onBacktabPressed: function (event) {
                                root.moveFocus(otherChannel, true);
                                event.accepted = true;
                            }
                            Keys.onReturnPressed: function (event) {
                                root.otherSelected = true;
                                root.localError = "";
                                usernameField.forceActiveFocus();
                                event.accepted = true;
                            }
                            Keys.onEnterPressed: function (event) {
                                root.otherSelected = true;
                                root.localError = "";
                                usernameField.forceActiveFocus();
                                event.accepted = true;
                            }
                            Keys.onSpacePressed: function (event) {
                                root.otherSelected = true;
                                root.localError = "";
                                usernameField.forceActiveFocus();
                                event.accepted = true;
                            }
                            Text {
                                id: otherLabel
                                anchors.centerIn: parent
                                text: tr("channel.other")
                                color: otherSelected ? sig.onSignalWell : sig.ink
                                font {
                                    family: Signal.FONT_SANS
                                    pixelSize: 13 * s
                                }
                            }
                            MouseArea {
                                id: otherMouse
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onClicked: {
                                    root.otherSelected = true;
                                    root.localError = "";
                                    usernameField.forceActiveFocus();
                                }
                            }
                        }
                    }

                    // Typed user name (manual channel).
                    Rectangle {
                        id: usernameBox
                        visible: !busy && (otherSelected || backend.users.length === 0)
                        width: parent.width
                        height: 40 * s
                        color: sig.sunken
                        radius: root.personalityRadii.small
                        border {
                            color: usernameField.activeFocus ? sig.focus : (localError !== "" ? sig.alert : root.personalityBorderColor)
                            width: usernameField.activeFocus ? 2 : root.personalityBorderWidth
                        }
                        TextInput {
                            id: usernameField
                            anchors {
                                fill: parent
                                margins: 10 * s
                            }
                            color: sig.ink
                            font {
                                family: Signal.FONT_SANS
                                pixelSize: 14 * s
                            }
                            clip: true
                            activeFocusOnTab: true
                            Accessible.role: Accessible.EditableText
                            Accessible.name: tr("a11y.username")
                            onTextChanged: {
                                if (text.trim() !== "" && root.localError === root.tr("noUser"))
                                    root.localError = "";
                            }
                            Keys.onTabPressed: function (event) {
                                root.moveFocus(usernameField, false);
                                event.accepted = true;
                            }
                            Keys.onBacktabPressed: function (event) {
                                root.moveFocus(usernameField, true);
                                event.accepted = true;
                            }
                            onAccepted: root.primaryAction()
                            Text {
                                visible: parent.text === ""
                                text: tr("user")
                                color: sig.inkMuted
                                font: parent.font
                            }
                        }
                    }

                    // The live PAM prompt, exactly as greetd phrases it.
                    Column {
                        visible: prompting
                        width: parent.width
                        spacing: 8 * s
                        Text {
                            width: parent.width
                            wrapMode: Text.WordWrap
                            text: backend.promptLabel
                            color: backend.promptKind === "error" ? sig.alert : sig.inkMuted
                            Accessible.role: backend.promptKind === "error" ? Accessible.AlertMessage : Accessible.StaticText
                            Accessible.name: text
                            font {
                                family: Signal.FONT_SANS
                                pixelSize: Math.max(13, Signal.TYPE.normal * s)
                            }
                        }
                        Rectangle {
                            id: promptBox
                            visible: backend.promptKind === "visible" || backend.promptKind === "secret"
                            width: parent.width
                            height: 40 * s
                            color: sig.sunken
                            radius: root.personalityRadii.small
                            border {
                                color: promptField.activeFocus ? sig.focus : root.personalityBorderColor
                                width: promptField.activeFocus ? 2 : root.personalityBorderWidth
                            }
                            TextInput {
                                id: promptField
                                anchors {
                                    left: parent.left
                                    top: parent.top
                                    bottom: parent.bottom
                                    right: revealBtn.visible ? revealBtn.left : parent.right
                                    leftMargin: 10 * s
                                    topMargin: 10 * s
                                    bottomMargin: 10 * s
                                    rightMargin: 8 * s
                                }
                                color: sig.ink
                                echoMode: (backend.promptKind === "secret" && !root.revealSecret) ? TextInput.Password : TextInput.Normal
                                font {
                                    family: Signal.FONT_SANS
                                    pixelSize: 14 * s
                                }
                                clip: true
                                activeFocusOnTab: true
                                Accessible.role: Accessible.EditableText
                                Accessible.name: backend.promptLabel !== "" ? backend.promptLabel : tr("a11y.password")
                                Accessible.passwordEdit: backend.promptKind === "secret" && !root.revealSecret
                                Keys.onTabPressed: function (event) {
                                    root.moveFocus(promptField, false);
                                    event.accepted = true;
                                }
                                Keys.onBacktabPressed: function (event) {
                                    root.moveFocus(promptField, true);
                                    event.accepted = true;
                                }
                                onAccepted: root.primaryAction()
                            }
                            Rectangle {
                                id: revealBtn
                                visible: backend.promptKind === "secret"
                                anchors.right: parent.right
                                anchors.rightMargin: 4 * s
                                anchors.verticalCenter: parent.verticalCenter
                                width: 32 * s
                                height: 32 * s
                                radius: root.personalityRadii.small
                                color: revealMouse.containsMouse ? sig.raised : "transparent"
                                Accessible.role: Accessible.Button
                                Accessible.name: root.revealSecret ? root.tr("a11y.hidePassword") : root.tr("a11y.showPassword")
                                Accessible.onPressAction: root.revealSecret = !root.revealSecret
                                Glyph {
                                    anchors.centerIn: parent
                                    name: root.revealSecret ? "eye-off" : "eye"
                                    size: 16 * s
                                    color: sig.inkMuted
                                }
                                MouseArea {
                                    id: revealMouse
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: root.revealSecret = !root.revealSecret
                                }
                            }
                        }
                    }

                    // Status line: glyph + words + colour (never colour alone),
                    // >= 13 px floor matching the SDDM greeter (greeter#45).
                    Row {
                        id: statusRow
                        visible: statusLabel.text !== ""
                        width: parent.width
                        spacing: Signal.SPACING.smaller

                        Glyph {
                            id: statusGlyph
                            anchors.verticalCenter: parent.verticalCenter
                            name: (statusIsBusy || statusIsInfo) ? "info-circle" : "alert-triangle"
                            size: 16 * s
                            color: statusLabel.color
                        }

                        Text {
                            id: statusLabel
                            anchors.verticalCenter: parent.verticalCenter
                            width: parent.width - statusGlyph.width - parent.spacing
                            wrapMode: Text.WordWrap
                            text: statusText()
                            color: statusIsAlert ? sig.alert : (statusIsCaps ? sig.signal : (statusIsBusy ? sig.phosphor : sig.cue))
                            Accessible.role: Accessible.AlertMessage
                            Accessible.name: text
                            font {
                                family: Signal.FONT_MONO
                                pixelSize: Math.max(13, Signal.TYPE.normal * s)
                                letterSpacing: 0.4
                            }
                        }
                    }

                    // Session selector: dropdown list matching SDDM's SignalSelect.
                    Row {
                        id: sessionRow
                        visible: !busy && !noSessions
                        width: parent.width
                        spacing: Signal.SPACING.smaller
                        z: 5

                        SignalSelect {
                            id: sessionSelector
                            width: parent.width - (expChip.visible ? expChip.width + parent.spacing : 0)
                            height: implicitHeight
                            enabled: !busy && !noSessions
                            sig: root.sig
                            lang: root.lang
                            fontScale: root.s
                            reducedMotion: root.reducedMotion
                            personalityId: root.personalityId
                            highContrast: root.highContrast
                            opensUp: true
                            eyebrow: root.tr("session")
                            accessibleName: root.tr("a11y.session")
                            model: sessionChoices
                            textRole: "name"
                            index: root.sessionIndex
                            onActivated: function (i) {
                                root.sessionIndex = i;
                                backend.dismissCrashNotice();
                            }
                            Keys.onTabPressed: function (event) {
                                root.moveFocus(sessionSelector, false);
                                event.accepted = true;
                            }
                            Keys.onBacktabPressed: function (event) {
                                root.moveFocus(sessionSelector, true);
                                event.accepted = true;
                            }
                        }

                        Rectangle {
                            id: expChip
                            visible: currentSessionExperimental
                            anchors.verticalCenter: parent.verticalCenter
                            width: expChipText.implicitWidth + 12 * s
                            height: 20 * s
                            radius: root.personalityRadii.small
                            color: "transparent"
                            border {
                                color: sig.ruleStrong
                                width: root.personalityBorderWidth
                            }
                            Text {
                                id: expChipText
                                anchors.centerIn: parent
                                text: tr("experimental")
                                color: sig.inkMuted
                                font {
                                    family: Signal.FONT_MONO
                                    pixelSize: Signal.TYPE.small * s
                                    letterSpacing: Signal.TYPE.small * s * 0.08
                                }
                            }
                        }
                    }

                    Row {
                        spacing: 8 * s
                        width: parent.width

                        Rectangle {
                            id: loginButton
                            width: parent.width - (busy ? 108 * s : 0)
                            height: 42 * s
                            radius: root.personalityRadii.small
                            color: (noSessions || !backend.daemonConnected) ? sig.raised : (loginMouse.pressed ? Qt.darker(sig.signal, 1.12) : (loginMouse.containsMouse ? Qt.lighter(sig.signal, 1.06) : sig.signal))
                            border {
                                color: activeFocus ? sig.focus : "transparent"
                                width: activeFocus ? 2 : 0
                            }
                            Behavior on color {
                                ColorAnimation {
                                    duration: Signal.fadeDuration("quick", root.reducedMotion, root.personalityId)
                                }
                            }
                            activeFocusOnTab: true
                            Accessible.role: Accessible.Button
                            Accessible.name: prompting ? tr("continue") : tr("a11y.login")
                            Accessible.onPressAction: root.primaryAction()
                            Keys.onTabPressed: function (event) {
                                root.moveFocus(loginButton, false);
                                event.accepted = true;
                            }
                            Keys.onBacktabPressed: function (event) {
                                root.moveFocus(loginButton, true);
                                event.accepted = true;
                            }
                            Keys.onReturnPressed: function (event) {
                                root.primaryAction();
                                event.accepted = true;
                            }
                            Keys.onEnterPressed: function (event) {
                                root.primaryAction();
                                event.accepted = true;
                            }
                            Keys.onSpacePressed: function (event) {
                                root.primaryAction();
                                event.accepted = true;
                            }
                            Keys.onPressed: function (event) {
                                if (event.modifiers === Qt.NoModifier || event.modifiers === Qt.ShiftModifier) {
                                    if (root.routeFirstKeystroke(event.text))
                                        event.accepted = true;
                                }
                            }
                            Text {
                                anchors.centerIn: parent
                                text: prompting ? tr("continue") : (busy ? tr("signingIn") : tr("login"))
                                color: (noSessions || !backend.daemonConnected) ? sig.inkFaint : sig.onSignal
                                font {
                                    family: Signal.FONT_SANS
                                    pixelSize: 14 * s
                                    weight: Font.Medium
                                }
                            }
                            MouseArea {
                                id: loginMouse
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onClicked: root.primaryAction()
                            }
                        }
                        Rectangle {
                            id: cancelButton
                            visible: busy
                            width: 100 * s
                            height: 42 * s
                            radius: root.personalityRadii.small
                            color: cancelMouse.pressed ? sig.lifted : (cancelMouse.containsMouse ? sig.raised : "transparent")
                            border {
                                color: activeFocus ? sig.focus : root.personalityBorderColor
                                width: activeFocus ? 2 : root.personalityBorderWidth
                            }
                            Behavior on color {
                                ColorAnimation {
                                    duration: Signal.fadeDuration("quick", root.reducedMotion, root.personalityId)
                                }
                            }
                            activeFocusOnTab: true
                            Accessible.role: Accessible.Button
                            Accessible.name: tr("a11y.cancel")
                            Accessible.onPressAction: backend.cancel()
                            Keys.onTabPressed: function (event) {
                                root.moveFocus(cancelButton, false);
                                event.accepted = true;
                            }
                            Keys.onBacktabPressed: function (event) {
                                root.moveFocus(cancelButton, true);
                                event.accepted = true;
                            }
                            Keys.onReturnPressed: function (event) {
                                backend.cancel();
                                event.accepted = true;
                            }
                            Keys.onEnterPressed: function (event) {
                                backend.cancel();
                                event.accepted = true;
                            }
                            Keys.onSpacePressed: function (event) {
                                backend.cancel();
                                event.accepted = true;
                            }
                            Text {
                                anchors.centerIn: parent
                                text: tr("cancel")
                                color: sig.inkMuted
                                font {
                                    family: Signal.FONT_SANS
                                    pixelSize: 13 * s
                                }
                            }
                            MouseArea {
                                id: cancelMouse
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onClicked: backend.cancel()
                            }
                        }
                    }
                }
            }
        }

        // ── Bottom rail ─────────────────────────────────────────────────────
        Text {
            anchors {
                bottom: parent.bottom
                right: parent.right
            }
            anchors.margins: root.margin
            text: "HORNERO SIGNAL · GREETD"
            color: sig.inkMuted
            font {
                family: Signal.FONT_MONO
                pixelSize: 10 * s
                letterSpacing: 2
            }
        }

        // ── Power confirmation ──────────────────────────────────────────────
        Rectangle {
            visible: pendingPower !== ""
            anchors.fill: parent
            color: Signal.alpha(sig.scrim, light ? 0.35 : 0.55)
            Accessible.role: Accessible.Dialog
            Accessible.name: tr("a11y.confirm")
            MouseArea {
                anchors.fill: parent
                onClicked: root.cancelPower()
            }

            Rectangle {
                anchors.centerIn: parent
                width: 360 * s
                height: confirmCol.implicitHeight + 36 * s
                color: sig.panel
                radius: root.personalityRadii.normal
                border {
                    color: sig.ruleStrong
                    width: root.personalityBorderWidth
                }
                MouseArea {
                    anchors.fill: parent
                } // swallow clicks inside the card

                Column {
                    id: confirmCol
                    anchors {
                        left: parent.left
                        right: parent.right
                        top: parent.top
                    }
                    anchors.margins: 18 * s
                    spacing: 16 * s
                    Text {
                        width: parent.width
                        wrapMode: Text.WordWrap
                        text: pendingPower === "" ? "" : tr("confirm." + pendingPower)
                        color: sig.ink
                        font {
                            family: Signal.FONT_SANS
                            pixelSize: 15 * s
                        }
                    }
                    Row {
                        spacing: 8 * s
                        anchors.right: parent.right
                        Rectangle {
                            id: confirmCancel
                            width: 110 * s
                            height: 36 * s
                            radius: root.personalityRadii.small
                            color: confirmCancelMouse.pressed ? sig.lifted : (confirmCancelMouse.containsMouse ? sig.raised : "transparent")
                            border {
                                color: activeFocus ? sig.focus : root.personalityBorderColor
                                width: activeFocus ? 2 : root.personalityBorderWidth
                            }
                            Behavior on color {
                                ColorAnimation {
                                    duration: Signal.fadeDuration("quick", root.reducedMotion, root.personalityId)
                                }
                            }
                            activeFocusOnTab: true
                            Accessible.role: Accessible.Button
                            Accessible.name: tr("a11y.cancel")
                            Accessible.onPressAction: root.cancelPower()
                            Keys.onEscapePressed: root.cancelPower()
                            Keys.onTabPressed: function (event) {
                                root.moveFocus(confirmCancel, false);
                                event.accepted = true;
                            }
                            Keys.onBacktabPressed: function (event) {
                                root.moveFocus(confirmCancel, true);
                                event.accepted = true;
                            }
                            Keys.onReturnPressed: function (event) {
                                root.cancelPower();
                                event.accepted = true;
                            }
                            Keys.onEnterPressed: function (event) {
                                root.cancelPower();
                                event.accepted = true;
                            }
                            Keys.onSpacePressed: function (event) {
                                root.cancelPower();
                                event.accepted = true;
                            }
                            Text {
                                anchors.centerIn: parent
                                text: tr("cancel")
                                color: sig.ink
                                font {
                                    family: Signal.FONT_SANS
                                    pixelSize: 13 * s
                                }
                            }
                            MouseArea {
                                id: confirmCancelMouse
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onClicked: root.cancelPower()
                            }
                        }
                        Rectangle {
                            id: confirmAction
                            readonly property bool isDestructive: pendingPower === "shutdown"
                            readonly property color baseFill: isDestructive ? sig.alert : sig.signal
                            width: 110 * s
                            height: 36 * s
                            radius: root.personalityRadii.small
                            color: confirmActionMouse.pressed ? Qt.darker(baseFill, 1.12) : (confirmActionMouse.containsMouse ? Qt.lighter(baseFill, 1.06) : baseFill)
                            border {
                                color: activeFocus ? sig.focus : "transparent"
                                width: activeFocus ? 2 : 0
                            }
                            Behavior on color {
                                ColorAnimation {
                                    duration: Signal.fadeDuration("quick", root.reducedMotion, root.personalityId)
                                }
                            }
                            activeFocusOnTab: true
                            Accessible.role: Accessible.Button
                            Accessible.name: pendingPower === "" ? "" : tr(pendingPower)
                            Accessible.onPressAction: root.runPower(root.pendingPower)
                            Keys.onEscapePressed: root.cancelPower()
                            Keys.onTabPressed: function (event) {
                                root.moveFocus(confirmAction, false);
                                event.accepted = true;
                            }
                            Keys.onBacktabPressed: function (event) {
                                root.moveFocus(confirmAction, true);
                                event.accepted = true;
                            }
                            Keys.onReturnPressed: function (event) {
                                root.runPower(root.pendingPower);
                                event.accepted = true;
                            }
                            Keys.onEnterPressed: function (event) {
                                root.runPower(root.pendingPower);
                                event.accepted = true;
                            }
                            Keys.onSpacePressed: function (event) {
                                root.runPower(root.pendingPower);
                                event.accepted = true;
                            }
                            Text {
                                anchors.centerIn: parent
                                text: pendingPower === "" ? "" : tr(pendingPower)
                                color: confirmAction.isDestructive ? sig.onAlert : sig.onSignal
                                font {
                                    family: Signal.FONT_SANS
                                    pixelSize: 13 * s
                                    weight: Font.Medium
                                }
                            }
                            MouseArea {
                                id: confirmActionMouse
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onClicked: root.runPower(root.pendingPower)
                            }
                        }
                    }
                }
            }
        }
    }

    // Escape leaves a power confirmation first, then the conversation.
    Shortcut {
        sequence: "Escape"
        onActivated: {
            if (pendingPower !== "")
                root.cancelPower();
            else if (busy)
                backend.cancel();
        }
    }

    Timer {
        id: armTimer
        interval: 60
        onTriggered: root.armed = true
    }

    Component.onCompleted: {
        rebuildSessionChoices();
        focusPromptStart();
        if (root.reducedMotion)
            root.armed = true;
        else
            armTimer.start();
    }
}

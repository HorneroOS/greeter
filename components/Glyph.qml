// Glyph — Hornero Glyphs for the greeter (RFC 0001 §3.4).
//
// The greeter cannot load the shell's assets/fonts/hornero-glyphs.ttf (it
// runs as the sddm user before any session, from its own theme directory),
// so it draws the handful of glyphs it needs as vector strokes with the
// same API: Glyph { name: "power" }. Paths are Tabler Icons outline
// geometry (MIT, (c) 2020-2024 Paweł Kuna; see NOTICE) on a 24 px grid,
// stroked at 1.75 px so they read as hairlines at 16-24 px.
import QtQuick
import QtQuick.Shapes

Item {
    id: glyph

    property string name: ""
    property color color: "#ECE6DA"
    property real stroke: 1.75
    property int size: 18

    readonly property var paths: ({
            "power": "M7 6a7.75 7.75 0 1 0 10 0 M12 4l0 8",
            "refresh": "M20 11a8.1 8.1 0 0 0 -15.5 -2 M4 5v4h4 M4 13a8.1 8.1 0 0 0 15.5 2 M20 19v-4h-4",
            "keyboard": "M4 6h16a2 2 0 0 1 2 2v8a2 2 0 0 1 -2 2h-16a2 2 0 0 1 -2 -2v-8a2 2 0 0 1 2 -2z M6 10l0 .01 M10 10l0 .01 M14 10l0 .01 M18 10l0 .01 M6 14l0 .01 M18 14l0 .01 M10 14l4 .01",
            "arrow-right": "M5 12l14 0 M13 18l6 -6 M13 6l6 6",
            "chevron-down": "M6 9l6 6l6 -6",
            "chevron-up": "M6 15l6 -6l6 6",
            "check": "M5 12l5 5l10 -10",
            "user": "M8 7a4 4 0 1 0 8 0a4 4 0 0 0 -8 0 M6 21v-2a4 4 0 0 1 4 -4h4a4 4 0 0 1 4 4v2",
            "lock": "M5 13a2 2 0 0 1 2 -2h10a2 2 0 0 1 2 2v6a2 2 0 0 1 -2 2h-10a2 2 0 0 1 -2 -2v-6z M11 16a1 1 0 1 0 2 0a1 1 0 0 0 -2 0 M8 11v-4a4 4 0 1 1 8 0v4",
            "user-plus": "M8 7a4 4 0 1 0 8 0a4 4 0 0 0 -8 0 M16 19h6 M19 16v6 M6 21v-2a4 4 0 0 1 4 -4h4",
            "moon": "M12 3c.132 0 .263 0 .393 0a7.5 7.5 0 0 0 7.92 12.446a9 9 0 1 1 -8.313 -12.454z",
            "info-circle": "M3 12a9 9 0 1 0 18 0a9 9 0 0 0 -18 0 M12 9h.01 M11 12h1v4h1",
            "alert-triangle": "M12 9v4 M10.363 3.591l-8.106 13.534a1.914 1.914 0 0 0 1.636 2.871h16.214a1.914 1.914 0 0 0 1.636 -2.87l-8.106 -13.536a1.914 1.914 0 0 0 -3.274 0z M12 16h.01",
            "eye": "M10 12a2 2 0 1 0 4 0a2 2 0 0 0 -4 0 M21 12c-2.4 4 -5.4 6 -9 6c-3.6 0 -6.6 -2 -9 -6c2.4 -4 5.4 -6 9 -6c3.6 0 6.6 2 9 6",
            "eye-off": "M10.585 10.587a2 2 0 0 0 2.829 2.828 M16.681 16.673a8.717 8.717 0 0 1 -4.681 1.327c-3.6 0 -6.6 -2 -9 -6c1.272 -2.12 2.712 -3.678 4.32 -4.674m2.86 -1.146a9.055 9.055 0 0 1 1.82 -.18c3.6 0 6.6 2 9 6c-.666 1.11 -1.379 2.067 -2.138 2.87 M3 3l18 18"
        })

    implicitWidth: size
    implicitHeight: size
    width: size
    height: size
    visible: name !== "" && paths[name] !== undefined

    Accessible.ignored: true

    Shape {
        anchors.centerIn: parent
        width: 24
        height: 24
        scale: glyph.size / 24
        preferredRendererType: Shape.CurveRenderer
        antialiasing: true

        ShapePath {
            strokeColor: glyph.color
            strokeWidth: glyph.stroke * 24 / glyph.size
            fillColor: "transparent"
            capStyle: ShapePath.RoundCap
            joinStyle: ShapePath.RoundJoin

            PathSvg {
                path: glyph.paths[glyph.name] || ""
            }
        }
    }
}

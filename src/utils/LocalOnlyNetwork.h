#pragma once

class QQmlEngine;

namespace mw {

// Stops the QML engine from fetching anything outside the app (qrc:, file:,
// data:). Other people's text can contain markup such as <img src="https://…">;
// without this, showing it would contact that server and reveal the viewer's
// IP address and when they read it.
void installLocalOnlyNetwork(QQmlEngine& engine);

} // namespace mw

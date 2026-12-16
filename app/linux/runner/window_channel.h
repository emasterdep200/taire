#ifndef RUNNER_WINDOW_CHANNEL_H_
#define RUNNER_WINDOW_CHANNEL_H_

#include <flutter_linux/flutter_linux.h>

// Registers "taire/window": frames of every Taire window on screen, so the
// Dart side can keep them joined (see lib/services/window_magnet.dart).
// Needs X11 or XWayland; on plain Wayland it reports itself unsupported.
void window_channel_register(GtkWindow* window, FlView* view);

#endif  // RUNNER_WINDOW_CHANNEL_H_

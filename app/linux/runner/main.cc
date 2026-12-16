#include "my_application.h"

int main(int argc, char** argv) {
  // Wayland does not let an app know or set where its windows are, which the
  // window magnet needs: prefer XWayland. GDK_BACKEND=wayland opts out.
  gdk_set_allowed_backends("x11,*");
  g_autoptr(MyApplication) app = my_application_new();
  return g_application_run(G_APPLICATION(app), argc, argv);
}

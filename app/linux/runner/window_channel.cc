#include "window_channel.h"

#ifdef GDK_WINDOWING_X11
#include <X11/Xatom.h>
#include <X11/Xlib.h>
#include <gdk/gdkx.h>
#endif

#include <vector>

namespace {

struct Channel {
  GtkWindow* window;
  FlMethodChannel* channel;
};

#ifdef GDK_WINDOWING_X11

constexpr char kMarker[] = "_TAIRE_WINDOW";

Atom atom(Display* dpy, const char* name) {
  return XInternAtom(dpy, name, False);
}

// Reads a 32-bit-format property as longs (how Xlib returns it).
std::vector<unsigned long> read_property(Display* dpy, Window w,
                                         const char* name) {
  std::vector<unsigned long> out;
  Atom type;
  int format;
  unsigned long count, left;
  unsigned char* data = nullptr;
  if (XGetWindowProperty(dpy, w, atom(dpy, name), 0, 4096, False,
                         AnyPropertyType, &type, &format, &count, &left,
                         &data) == Success &&
      data != nullptr) {
    if (format == 32) {
      auto* values = reinterpret_cast<unsigned long*>(data);
      out.assign(values, values + count);
    }
    XFree(data);
  }
  return out;
}

bool has_state(Display* dpy, Window w, const char* state) {
  const Atom wanted = atom(dpy, state);
  for (unsigned long s : read_property(dpy, w, "_NET_WM_STATE")) {
    if (s == wanted) return true;
  }
  return false;
}

// Distance from the X window to the frame the user sees: client-side
// decorations include an invisible shadow, server-side ones add a border.
struct Insets {
  long left = 0, right = 0, top = 0, bottom = 0;
};

Insets frame_insets(Display* dpy, Window w) {
  auto v = read_property(dpy, w, "_GTK_FRAME_EXTENTS");
  long sign = 1;
  if (v.size() != 4) {
    v = read_property(dpy, w, "_NET_FRAME_EXTENTS");
    sign = -1;
  }
  Insets i;
  if (v.size() == 4) {
    i.left = sign * static_cast<long>(v[0]);
    i.right = sign * static_cast<long>(v[1]);
    i.top = sign * static_cast<long>(v[2]);
    i.bottom = sign * static_cast<long>(v[3]);
  }
  return i;
}

void send_to_wm(Display* dpy, Window w, const char* message, long a, long b,
                long c, long d, long e) {
  XEvent ev = {};
  ev.xclient.type = ClientMessage;
  ev.xclient.window = w;
  ev.xclient.message_type = atom(dpy, message);
  ev.xclient.format = 32;
  const long data[] = {a, b, c, d, e};
  for (int i = 0; i < 5; i++) ev.xclient.data.l[i] = data[i];
  XSendEvent(dpy, DefaultRootWindow(dpy), False,
             SubstructureRedirectMask | SubstructureNotifyMask, &ev);
}

GdkDisplay* x11_display(Channel* self) {
  GdkDisplay* display = gtk_widget_get_display(GTK_WIDGET(self->window));
  return GDK_IS_X11_DISPLAY(display) ? display : nullptr;
}

Window own_xid(Channel* self) {
  return gdk_x11_window_get_xid(
      gtk_widget_get_window(GTK_WIDGET(self->window)));
}

// {id, x, y, w, h, normal, active} in root pixels, or null if it is gone.
FlValue* describe(Display* dpy, Window w) {
  Window root, child;
  int x, y;
  unsigned int width, height, border, depth;
  if (!XGetGeometry(dpy, w, &root, &x, &y, &width, &height, &border, &depth) ||
      !XTranslateCoordinates(dpy, w, root, 0, 0, &x, &y, &child)) {
    return nullptr;
  }
  const Insets in = frame_insets(dpy, w);
  const bool normal = !has_state(dpy, w, "_NET_WM_STATE_MAXIMIZED_VERT") &&
                      !has_state(dpy, w, "_NET_WM_STATE_MAXIMIZED_HORZ") &&
                      !has_state(dpy, w, "_NET_WM_STATE_FULLSCREEN");
  const auto active = read_property(dpy, root, "_NET_ACTIVE_WINDOW");
  FlValue* m = fl_value_new_map();
  fl_value_set_string_take(m, "id", fl_value_new_int(w));
  fl_value_set_string_take(m, "x", fl_value_new_int(x + in.left));
  fl_value_set_string_take(m, "y", fl_value_new_int(y + in.top));
  fl_value_set_string_take(
      m, "w", fl_value_new_int(static_cast<long>(width) - in.left - in.right));
  fl_value_set_string_take(
      m, "h", fl_value_new_int(static_cast<long>(height) - in.top - in.bottom));
  fl_value_set_string_take(m, "normal", fl_value_new_bool(normal));
  fl_value_set_string_take(
      m, "active", fl_value_new_bool(!active.empty() && active[0] == w));
  return m;
}

// The other Taire windows the user can see: same desktop, not minimized.
FlValue* peers(Channel* self, Display* dpy) {
  const Window own = own_xid(self);
  const Window root = DefaultRootWindow(dpy);
  const auto desktop = read_property(dpy, own, "_NET_WM_DESKTOP");
  FlValue* list = fl_value_new_list();
  for (unsigned long w : read_property(dpy, root, "_NET_CLIENT_LIST")) {
    if (w == own || read_property(dpy, w, kMarker).empty() ||
        read_property(dpy, w, "_NET_WM_DESKTOP") != desktop ||
        has_state(dpy, w, "_NET_WM_STATE_HIDDEN")) {
      continue;
    }
    FlValue* m = describe(dpy, w);
    if (m != nullptr) fl_value_append_take(list, m);
  }
  return list;
}

long arg(FlValue* args, const char* key) {
  FlValue* v = fl_value_lookup_string(args, key);
  return v != nullptr && fl_value_get_type(v) == FL_VALUE_TYPE_INT
             ? fl_value_get_int(v)
             : 0;
}

// Asks the window manager to place a window (ours or a peer's) so that its
// visible frame is x, y, w, h.
void set_frame(Display* dpy, FlValue* args) {
  const Window w = arg(args, "id");
  // Only ever touch Taire windows.
  if (w == None || read_property(dpy, w, kMarker).empty()) return;
  if (has_state(dpy, w, "_NET_WM_STATE_MAXIMIZED_VERT") ||
      has_state(dpy, w, "_NET_WM_STATE_MAXIMIZED_HORZ")) {
    send_to_wm(dpy, w, "_NET_WM_STATE", 0 /* remove */,
               atom(dpy, "_NET_WM_STATE_MAXIMIZED_VERT"),
               atom(dpy, "_NET_WM_STATE_MAXIMIZED_HORZ"), 1, 0);
  }
  const Insets in = frame_insets(dpy, w);
  // Static gravity: the coordinates are those of the X window itself.
  const long flags = StaticGravity | (0xf << 8) | (1 << 12);
  send_to_wm(dpy, w, "_NET_MOVERESIZE_WINDOW", flags, arg(args, "x") - in.left,
             arg(args, "y") - in.top, arg(args, "w") + in.left + in.right,
             arg(args, "h") + in.top + in.bottom);
}

// Usable area (without panels) of the monitor this window is on.
FlValue* work_area(Channel* self, GdkDisplay* display) {
  GdkWindow* window = gtk_widget_get_window(GTK_WIDGET(self->window));
  GdkMonitor* monitor = gdk_display_get_monitor_at_window(display, window);
  GdkRectangle r;
  gdk_monitor_get_workarea(monitor, &r);
  const int scale = gdk_monitor_get_scale_factor(monitor);
  FlValue* m = fl_value_new_map();
  fl_value_set_string_take(m, "x", fl_value_new_int(r.x * scale));
  fl_value_set_string_take(m, "y", fl_value_new_int(r.y * scale));
  fl_value_set_string_take(m, "w", fl_value_new_int(r.width * scale));
  fl_value_set_string_take(m, "h", fl_value_new_int(r.height * scale));
  return m;
}

void notify_changed(Channel* self) {
  GdkDisplay* display = x11_display(self);
  if (display == nullptr) return;
  gdk_x11_display_error_trap_push(display);
  g_autoptr(FlValue) frame =
      describe(gdk_x11_display_get_xdisplay(display), own_xid(self));
  gdk_x11_display_error_trap_pop_ignored(display);
  if (frame != nullptr) {
    fl_method_channel_invoke_method(self->channel, "changed", frame, nullptr,
                                    nullptr, nullptr);
  }
}

gboolean configure_cb(GtkWidget*, GdkEvent*, gpointer data) {
  notify_changed(static_cast<Channel*>(data));
  return FALSE;
}

#endif  // GDK_WINDOWING_X11

void method_call_cb(FlMethodChannel*, FlMethodCall* call, gpointer data) {
  g_autoptr(FlMethodResponse) response = nullptr;
#ifdef GDK_WINDOWING_X11
  auto* self = static_cast<Channel*>(data);
  const gchar* method = fl_method_call_get_name(call);
  GdkDisplay* display = x11_display(self);
  if (display != nullptr) {
    Display* dpy = gdk_x11_display_get_xdisplay(display);
    g_autoptr(FlValue) result = nullptr;
    bool known = true;
    // A peer may close at any moment: its X errors must not abort us.
    gdk_x11_display_error_trap_push(display);
    if (g_strcmp0(method, "self") == 0) {
      result = describe(dpy, own_xid(self));
    } else if (g_strcmp0(method, "peers") == 0) {
      result = peers(self, dpy);
    } else if (g_strcmp0(method, "workArea") == 0) {
      result = work_area(self, display);
    } else if (g_strcmp0(method, "setFrame") == 0) {
      set_frame(dpy, fl_method_call_get_args(call));
      XFlush(dpy);
    } else {
      known = false;
    }
    gdk_x11_display_error_trap_pop_ignored(display);
    if (known) {
      response = FL_METHOD_RESPONSE(fl_method_success_response_new(result));
    }
  }
#endif
  // Also the answer on plain Wayland: Dart then hides the magnet.
  if (response == nullptr) {
    response = FL_METHOD_RESPONSE(fl_method_not_implemented_response_new());
  }
  fl_method_call_respond(call, response, nullptr);
}

void channel_free(gpointer data) {
  auto* self = static_cast<Channel*>(data);
  g_object_unref(self->channel);
  delete self;
}

}  // namespace

void window_channel_register(GtkWindow* window, FlView* view) {
  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  auto* self = new Channel{window, nullptr};
  self->channel = fl_method_channel_new(
      fl_engine_get_binary_messenger(fl_view_get_engine(view)), "taire/window",
      FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(self->channel, method_call_cb, self,
                                            nullptr);
  g_object_set_data_full(G_OBJECT(window), "taire-window-channel", self,
                         channel_free);
#ifdef GDK_WINDOWING_X11
  GdkDisplay* display = x11_display(self);
  if (display == nullptr) return;
  Display* dpy = gdk_x11_display_get_xdisplay(display);
  const long one = 1;
  XChangeProperty(dpy, own_xid(self), atom(dpy, kMarker), XA_CARDINAL, 32,
                  PropModeReplace, reinterpret_cast<const unsigned char*>(&one),
                  1);
  g_signal_connect(window, "configure-event", G_CALLBACK(configure_cb), self);
#endif
}

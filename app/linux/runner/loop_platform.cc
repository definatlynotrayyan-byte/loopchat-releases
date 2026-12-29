#include "loop_platform.h"

#include <gio/gio.h>
#include <sys/statvfs.h>
#include <cstring>

namespace {
constexpr gsize kClipboardLimit = 64 * 1024 * 1024;

void respond(FlMethodCall* call, FlValue* value) {
  g_autoptr(FlMethodResponse) response = FL_METHOD_RESPONSE(fl_method_success_response_new(value));
  fl_method_call_respond(call, response, nullptr);
}

void error(FlMethodCall* call, const char* code, const char* message) {
  fl_method_call_respond_error(call, code, message, nullptr, nullptr);
}

void clipboard_image(GtkClipboard*, GdkPixbuf* pixbuf, gpointer user_data) {
  g_autoptr(FlMethodCall) call = FL_METHOD_CALL(user_data);
  g_autoptr(FlValue) value = fl_value_new_map();
  if (pixbuf) {
    const int width = gdk_pixbuf_get_width(pixbuf), height = gdk_pixbuf_get_height(pixbuf);
    if (width > 0 && height > 0 && width <= 8192 && height <= 8192 &&
        static_cast<gint64>(width) * height <= 16777216) {
      gchar* png = nullptr;
      gsize size = 0;
      if (gdk_pixbuf_save_to_buffer(pixbuf, &png, &size, "png", nullptr, nullptr)) {
        if (size <= kClipboardLimit) {
          fl_value_set_string_take(value, "png", fl_value_new_uint8_list(reinterpret_cast<const uint8_t*>(png), size));
        }
        g_free(png);
      }
    }
  }
  respond(call, value);
}

void clipboard_uris(GtkClipboard* clipboard, gchar** uris, gpointer user_data) {
  auto* call = FL_METHOD_CALL(user_data);
  g_autoptr(FlValue) files = fl_value_new_list();
  if (uris) {
    for (int i = 0; i < 32 && uris[i]; ++i) {
      g_autofree gchar* hostname = nullptr;
      g_autofree gchar* filename = g_filename_from_uri(uris[i], &hostname, nullptr);
      // No remote mount/URL dereference, command execution or HTTP download.
      if (filename && (!hostname || !*hostname || !strcmp(hostname, "localhost")) &&
          g_utf8_validate(filename, -1, nullptr) && strlen(filename) <= 32767) {
        fl_value_append_take(files, fl_value_new_string(filename));
      }
    }
  }
  if (fl_value_get_length(files)) {
    g_autoptr(FlValue) value = fl_value_new_map();
    fl_value_set_string(value, "files", files);
    respond(call, value);
    g_object_unref(call);
  } else {
    gtk_clipboard_request_image(clipboard, clipboard_image, call);
  }
}

void link_opened(GObject*, GAsyncResult* result, gpointer user_data) {
  g_autoptr(FlMethodCall) call = FL_METHOD_CALL(user_data);
  g_autoptr(GError) failure = nullptr;
  if (g_app_info_launch_default_for_uri_finish(result, &failure)) respond(call, nullptr);
  else error(call, "open_link", "No browser could open this link.");
}

void sharing(FlMethodChannel*, FlMethodCall* call, gpointer) {
  const gchar* method = fl_method_call_get_name(call);
  if (!strcmp(method, "readAttachments")) {
    gtk_clipboard_request_uris(gtk_clipboard_get(GDK_SELECTION_CLIPBOARD), clipboard_uris, g_object_ref(call));
  } else if (!strcmp(method, "availableStorage")) {
    struct statvfs space;
    if (statvfs(g_get_user_data_dir(), &space) == 0 || statvfs(g_get_home_dir(), &space) == 0) {
      g_autoptr(FlValue) value = fl_value_new_int(static_cast<int64_t>(space.f_bavail) * space.f_frsize);
      respond(call, value);
    } else respond(call, nullptr);
  } else if (!strcmp(method, "openLink")) {
    FlValue* args = fl_method_call_get_args(call);
    FlValue* address = args && fl_value_get_type(args) == FL_VALUE_TYPE_MAP ? fl_value_lookup_string(args, "url") : nullptr;
    const char* text = address && fl_value_get_type(address) == FL_VALUE_TYPE_STRING ? fl_value_get_string(address) : nullptr;
    g_autoptr(GUri) uri = text && strlen(text) <= 8192 ? g_uri_parse(text, G_URI_FLAGS_NONE, nullptr) : nullptr;
    const char* scheme = uri ? g_uri_get_scheme(uri) : nullptr;
    if (!scheme || (g_ascii_strcasecmp(scheme, "https") && g_ascii_strcasecmp(scheme, "http")) ||
        !g_uri_get_host(uri) || g_uri_get_userinfo(uri)) {
      error(call, "invalid_link", "This link cannot be opened safely.");
      return;
    }
    g_app_info_launch_default_for_uri_async(text, nullptr, nullptr, link_opened, g_object_ref(call));
  } else {
    // Linux frame extraction uses the existing bounded ffmpeg path in Dart.
    fl_method_call_respond_not_implemented(call, nullptr);
  }
}

void bluez_reply(GObject* connection, GAsyncResult* result, gpointer user_data) {
  g_autoptr(FlMethodCall) call = FL_METHOD_CALL(user_data);
  g_autoptr(GVariant) objects = g_dbus_connection_call_finish(G_DBUS_CONNECTION(connection), result, nullptr);
  bool adapter = false;
  if (objects) {
    g_autoptr(GVariant) rows = g_variant_get_child_value(objects, 0);
    GVariantIter iterator;
    g_variant_iter_init(&iterator, rows);
    const gchar* path = nullptr;
    GVariant* interfaces = nullptr;
    while (g_variant_iter_next(&iterator, "{&o@a{sa{sv}}}", &path, &interfaces)) {
      GVariant* properties = g_variant_lookup_value(interfaces, "org.bluez.Adapter1", G_VARIANT_TYPE("a{sv}"));
      if (properties) { adapter = true; g_variant_unref(properties); }
      g_variant_unref(interfaces);
    }
  }
  g_autoptr(FlValue) value = fl_value_new_map();
  fl_value_set_string_take(value, "central", fl_value_new_bool(adapter));
  // The installed bluetooth_low_energy Linux implementation cannot advertise.
  fl_value_set_string_take(value, "peripheral", fl_value_new_bool(false));
  fl_value_set_string_take(value, "detail", fl_value_new_string(adapter
      ? "Bluetooth scanning available. Use local Wi-Fi or internet to receive nearby connections."
      : "No BlueZ Bluetooth adapter found. Internet messaging still works."));
  respond(call, value);
}

void system_bus(GObject*, GAsyncResult* result, gpointer user_data) {
  auto* call = FL_METHOD_CALL(user_data);
  g_autoptr(GDBusConnection) connection = g_bus_get_finish(result, nullptr);
  if (!connection) {
    g_autoptr(FlValue) value = fl_value_new_map();
    fl_value_set_string_take(value, "central", fl_value_new_bool(false));
    fl_value_set_string_take(value, "peripheral", fl_value_new_bool(false));
    fl_value_set_string_take(value, "detail", fl_value_new_string("Bluetooth system service unavailable. Internet messaging still works."));
    respond(call, value);
    g_object_unref(call);
    return;
  }
  g_dbus_connection_call(connection, "org.bluez", "/", "org.freedesktop.DBus.ObjectManager", "GetManagedObjects",
      nullptr, G_VARIANT_TYPE("(a{oa{sa{sv}}})"), G_DBUS_CALL_FLAGS_NONE, 4000, nullptr, bluez_reply, call);
}

void capabilities(FlMethodChannel*, FlMethodCall* call, gpointer user_data) {
  const gchar* method = fl_method_call_get_name(call);
  if (!strcmp(method, "activate")) {
    gtk_window_present(GTK_WINDOW(user_data));
    respond(call, nullptr);
  } else if (!strcmp(method, "inspect")) {
    g_bus_get(G_BUS_TYPE_SYSTEM, nullptr, system_bus, g_object_ref(call));
  } else fl_method_call_respond_not_implemented(call, nullptr);
}
}  // namespace

void loop_platform_register(FlView* view, GtkWindow* window) {
  FlBinaryMessenger* messenger = fl_engine_get_binary_messenger(fl_view_get_engine(view));
  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  g_autoptr(FlMethodChannel) sharing_channel = fl_method_channel_new(messenger, "dev.loopchat/sharing", FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(sharing_channel, sharing, nullptr, nullptr);
  g_autoptr(FlMethodChannel) capabilities_channel = fl_method_channel_new(messenger, "dev.loopchat/capabilities", FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(capabilities_channel, capabilities, g_object_ref(window), g_object_unref);
}

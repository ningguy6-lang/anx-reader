#include "my_application.h"

#include <flutter_linux/flutter_linux.h>
#ifdef GDK_WINDOWING_X11
#include <gdk/gdkx.h>
#endif

#include "flutter/generated_plugin_registrant.h"
#include <webview_cef/webview_cef_plugin.h>

struct _MyApplication {
  GtkApplication parent_instance;
  char** dart_entrypoint_arguments;
};

G_DEFINE_TYPE(MyApplication, my_application, GTK_TYPE_APPLICATION)

// Load bundle icon (data/anx-reader.png next to the binary) onto a window.
static void my_application_apply_window_icon(GtkWindow* window) {
  g_autoptr(GError) icon_error = nullptr;
  g_autofree gchar* exe_path = g_file_read_link("/proc/self/exe", nullptr);
  if (exe_path == nullptr) {
    return;
  }
  g_autofree gchar* exe_dir = g_path_get_dirname(exe_path);
  g_autofree gchar* icon_path =
      g_build_filename(exe_dir, "data", "anx-reader.png", nullptr);
  if (!g_file_test(icon_path, G_FILE_TEST_IS_REGULAR)) {
    g_warning("Window icon not found at %s", icon_path);
    return;
  }
  gtk_window_set_default_icon_from_file(icon_path, &icon_error);
  if (icon_error != nullptr) {
    g_warning("Failed to set default window icon: %s", icon_error->message);
    g_clear_error(&icon_error);
  }
  gtk_window_set_icon_from_file(window, icon_path, &icon_error);
  if (icon_error != nullptr) {
    g_warning("Failed to set window icon: %s", icon_error->message);
  }
}

static gboolean my_application_reapply_window_icon(gpointer user_data) {
  my_application_apply_window_icon(GTK_WINDOW(user_data));
  return G_SOURCE_REMOVE;
}


struct VoiceShortcut {
  guint key = 0;
  guint modifiers = 0;
};

static void configure_voice_shortcut(FlMethodChannel*, FlMethodCall* call, gpointer data) {
  FlValue* arg = fl_method_call_get_args(call);
  if (g_strcmp0(fl_method_call_get_name(call), "set") != 0 ||
      fl_value_get_type(arg) != FL_VALUE_TYPE_STRING) {
    fl_method_call_respond_not_implemented(call, nullptr);
    return;
  }
  g_auto(GStrv) parts = g_strsplit(fl_value_get_string(arg), "+", -1);
  VoiceShortcut shortcut;
  for (guint i = 0; parts[i] != nullptr; ++i) {
    if (g_str_equal(parts[i], "control")) {
      shortcut.modifiers |= GDK_CONTROL_MASK;
    } else if (g_str_equal(parts[i], "alt")) {
      shortcut.modifiers |= GDK_MOD1_MASK;
    } else if (g_str_equal(parts[i], "shift")) {
      shortcut.modifiers |= GDK_SHIFT_MASK;
    } else {
      g_autofree gchar* key = g_ascii_strup(parts[i], -1);
      shortcut.key = gdk_keyval_to_lower(gdk_keyval_from_name(key));
    }
  }
  if (shortcut.key == 0 || shortcut.key == GDK_KEY_VoidSymbol) {
    fl_method_call_respond_error(call, "shortcut", "Invalid shortcut", nullptr, nullptr);
    return;
  }
  *static_cast<VoiceShortcut*>(data) = shortcut;
  fl_method_call_respond_success(call, nullptr, nullptr);
}

// Keep application shortcuts available even when the book has CEF focus.
static gboolean forward_key_to_cef(GtkWidget* widget, GdkEventKey* event, gpointer data) {
  const auto& voice = *static_cast<VoiceShortcut*>(data);
  const auto key = gdk_keyval_to_lower(event->keyval);
  const guint modifiers = event->state & gtk_accelerator_get_default_mod_mask();
  if ((key == GDK_KEY_w && modifiers == GDK_CONTROL_MASK) ||
      (key == voice.key && modifiers == voice.modifiers)) {
    return FALSE;
  }
  return processKeyEventForCEF(widget, event, nullptr);
}

// Implements GApplication::activate.
static void my_application_activate(GApplication* application) {
  MyApplication* self = MY_APPLICATION(application);
  GtkWindow* window =
      GTK_WINDOW(gtk_application_window_new(GTK_APPLICATION(application)));

  // Use a header bar when running in GNOME as this is the common style used
  // by applications and is the setup most users will be using (e.g. Ubuntu
  // desktop).
  // If running on X and not using GNOME then just use a traditional title bar
  // in case the window manager does more exotic layout, e.g. tiling.
  // If running on Wayland assume the header bar will work (may need changing
  // if future cases occur).
  gboolean use_header_bar = TRUE;
#ifdef GDK_WINDOWING_X11
  GdkScreen* screen = gtk_window_get_screen(window);
  if (GDK_IS_X11_SCREEN(screen)) {
    const gchar* wm_name = gdk_x11_screen_get_window_manager_name(screen);
    if (g_strcmp0(wm_name, "GNOME Shell") != 0) {
      use_header_bar = FALSE;
    }
  }
#endif
  if (use_header_bar) {
    GtkHeaderBar* header_bar = GTK_HEADER_BAR(gtk_header_bar_new());
    gtk_widget_show(GTK_WIDGET(header_bar));
    gtk_header_bar_set_title(header_bar, "Anx Reader");
    gtk_header_bar_set_show_close_button(header_bar, TRUE);
    gtk_window_set_titlebar(window, GTK_WIDGET(header_bar));
  } else {
    gtk_window_set_title(window, "Anx Reader");
  }

  gtk_window_set_default_size(window, 1280, 720);
  // Early apply; CEF/Flutter may clear _NET_WM_ICON during embed — reapply below.
  my_application_apply_window_icon(window);

  gtk_widget_show(GTK_WIDGET(window));

  g_autoptr(FlDartProject) project = fl_dart_project_new();
  fl_dart_project_set_dart_entrypoint_arguments(project, self->dart_entrypoint_arguments);

  FlView* view = fl_view_new(project);
  auto* voice = new VoiceShortcut();
  g_object_set_data_full(G_OBJECT(view), "voice-shortcut", voice,
                         [](gpointer p) { delete static_cast<VoiceShortcut*>(p); });
  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  g_autoptr(FlMethodChannel) binding = fl_method_channel_new(
      fl_engine_get_binary_messenger(fl_view_get_engine(view)), "anx/voice/binding",
      FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(binding, configure_voice_shortcut, voice, nullptr);
  g_signal_connect(view, "key_press_event", G_CALLBACK(forward_key_to_cef), voice);
  g_signal_connect(view, "key_release_event", G_CALLBACK(forward_key_to_cef), voice);
  gtk_widget_show(GTK_WIDGET(view));
  gtk_container_add(GTK_CONTAINER(window), GTK_WIDGET(view));

  fl_register_plugins(FL_PLUGIN_REGISTRY(view));

  gtk_widget_grab_focus(GTK_WIDGET(view));

  // Re-apply after CEF/plugin init; also once more on idle in case embed is async.
  my_application_apply_window_icon(window);
  g_idle_add(my_application_reapply_window_icon, window);
  g_timeout_add(500, my_application_reapply_window_icon, window);
}

// Implements GApplication::local_command_line.
static gboolean my_application_local_command_line(GApplication* application, gchar*** arguments, int* exit_status) {
  MyApplication* self = MY_APPLICATION(application);
  // Strip out the first argument as it is the binary name.
  self->dart_entrypoint_arguments = g_strdupv(*arguments + 1);

  g_autoptr(GError) error = nullptr;
  if (!g_application_register(application, nullptr, &error)) {
     g_warning("Failed to register: %s", error->message);
     *exit_status = 1;
     return TRUE;
  }

  g_application_activate(application);
  *exit_status = 0;

  return TRUE;
}

// Implements GApplication::startup.
static void my_application_startup(GApplication* application) {
  //MyApplication* self = MY_APPLICATION(object);

  // Perform any actions required at application startup.

  G_APPLICATION_CLASS(my_application_parent_class)->startup(application);
}

// Implements GApplication::shutdown.
static void my_application_shutdown(GApplication* application) {
  //MyApplication* self = MY_APPLICATION(object);

  // Perform any actions required at application shutdown.

  G_APPLICATION_CLASS(my_application_parent_class)->shutdown(application);
}

// Implements GObject::dispose.
static void my_application_dispose(GObject* object) {
  MyApplication* self = MY_APPLICATION(object);
  g_clear_pointer(&self->dart_entrypoint_arguments, g_strfreev);
  G_OBJECT_CLASS(my_application_parent_class)->dispose(object);
}

static void my_application_class_init(MyApplicationClass* klass) {
  G_APPLICATION_CLASS(klass)->activate = my_application_activate;
  G_APPLICATION_CLASS(klass)->local_command_line = my_application_local_command_line;
  G_APPLICATION_CLASS(klass)->startup = my_application_startup;
  G_APPLICATION_CLASS(klass)->shutdown = my_application_shutdown;
  G_OBJECT_CLASS(klass)->dispose = my_application_dispose;
}

static void my_application_init(MyApplication* self) {}

MyApplication* my_application_new() {
  return MY_APPLICATION(g_object_new(my_application_get_type(),
                                     "application-id", APPLICATION_ID,
                                     "flags", G_APPLICATION_NON_UNIQUE,
                                     nullptr));
}

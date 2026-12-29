#ifndef LOOP_PLATFORM_H_
#define LOOP_PLATFORM_H_
#include <flutter_linux/flutter_linux.h>
#include <gtk/gtk.h>
void loop_platform_register(FlView* view, GtkWindow* window);
#endif

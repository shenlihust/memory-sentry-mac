#ifndef MEMORY_SENTRY_UI_H
#define MEMORY_SENTRY_UI_H

#include <stdbool.h>
#include <stdint.h>

int ms_run_app(void);
char *ms_snapshot_json(void);
char *ms_ports_snapshot_json(void);
void ms_free_string(char *value);
int32_t ms_terminate_group(const char *group_id, bool force);
int32_t ms_terminate_port_process(int32_t pid, uint16_t port, bool force);
bool ms_action_binding_regression_test(void);
bool ms_port_action_binding_regression_test(void);
bool ms_automatic_refresh_visibility_regression_test(void);

#endif

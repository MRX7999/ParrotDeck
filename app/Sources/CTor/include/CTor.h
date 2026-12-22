// The public part of Tor's tor_api.h; the library itself comes from app/Vendor.
#ifndef PARROTDECK_CTOR_H
#define PARROTDECK_CTOR_H
typedef struct tor_main_configuration_t tor_main_configuration_t;
tor_main_configuration_t *tor_main_configuration_new(void);
int tor_main_configuration_set_command_line(tor_main_configuration_t *cfg, int argc, char *argv[]);
int tor_main_configuration_setup_control_socket(tor_main_configuration_t *cfg);
const char *tor_api_get_provider_version(void);
int tor_run_main(const tor_main_configuration_t *cfg);
#endif

/* SPDX-License-Identifier: GPL-3.0-or-later */
#include "tva_client.h"

#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

/* The production client uses Mesa's environment lookup for these tests. */
const char *os_get_option(const char *name)
{
    return getenv(name);
}

int main(int argc, char **argv)
{
    if (argc != 2) {
        fprintf(stderr, "usage: %s EXPECTED_PROTOCOL_ERROR\n", argv[0]);
        return 2;
    }

    struct tva_error error = {0};
    struct tva_session_config config;
    tva_session_config_defaults(&config);
    config.codec = CODEC_HEVC_MAIN10;
    config.width = config.height = 128;
    const char *control_shm = getenv("TERMUX_VA_SHM_ON_CONTROL");
    config.want_shm = control_shm && !strcmp(control_shm, "1");
    struct tva_session *session = tva_session_create(&config, &error);
    if (!session) {
        fprintf(stderr, "handshake failed: %s\n", error.msg);
        return 1;
    }

    struct tva_frame frame;
    int status = tva_session_next_frame(session, &frame, 1000);
    printf("status=%d reason=%s\n", status, tva_session_last_error(session));
    bool pass = status == TVA_ERR_PROTOCOL &&
                strstr(tva_session_last_error(session), argv[1]);
    if (status == TVA_OK)
        tva_session_release_frame(session, &frame);
    tva_session_destroy(session);
    return pass ? 0 : 1;
}

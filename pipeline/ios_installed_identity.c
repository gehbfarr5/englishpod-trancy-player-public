/* Read the installed EnglishPod identity from one selected Wi-Fi device.
 * Use subprocess.run(input=..., capture_output=True, timeout=...). The parent
 * consumes the returned plist in memory and must not log its contents. */
#include <ctype.h>
#include <libimobiledevice/installation_proxy.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <sys/stat.h>
#include <unistd.h>

static int read_udid(char input[43]) {
    size_t n = fread(input, 1, 43, stdin);
    if (ferror(stdin) || !feof(stdin) || n == 0) return 0;
    if (input[n - 1] == '\n') --n;
    if (n && input[n - 1] == '\r') --n;
    if (n != 25 && n != 40) return 0;
    for (size_t i = 0; i < n; i++) {
        if (n == 25 && i == 8) {
            if (input[i] != '-') return 0;
        } else if (!isxdigit((unsigned char)input[i])) {
            return 0;
        }
    }
    input[n] = '\0';
    return 1;
}

static const char *field(plist_t dict, const char *name) {
    plist_t item = plist_dict_get_item(dict, name);
    if (!item || plist_get_node_type(item) != PLIST_STRING) return NULL;
    const char *text = plist_get_string_ptr(item, NULL);
    return text && *text ? text : NULL;
}

static const char *emit_identity(plist_t row, int include_entitlements) {
    plist_t ent = plist_dict_get_item(row, "Entitlements");
    if (!ent || plist_get_node_type(ent) != PLIST_DICT) return "missing entitlements";
    const char *team = field(row, "TeamIdentifier");
    const char *signed_team = field(ent, "com.apple.developer.team-identifier");
    if (team && signed_team && strcmp(team, signed_team)) return "ambiguous team";
    const char *app_id = field(ent, "application-identifier");
    const char *version = field(row, "CFBundleShortVersionString");
    const char *build = field(row, "CFBundleVersion");
    if (!team) team = signed_team;
    if (!team || !app_id || !version || !build) return "incomplete identity";

    plist_t out = plist_new_dict();
    if (!out) return "allocation failed";
    plist_dict_set_item(out, "application-identifier", plist_new_string(app_id));
    plist_dict_set_item(out, "team", plist_new_string(team));
    plist_dict_set_item(out, "version", plist_new_string(version));
    plist_dict_set_item(out, "build", plist_new_string(build));
    if (include_entitlements) {
        plist_t ent_copy = plist_copy(ent);
        if (!ent_copy) {
            plist_free(out);
            return "allocation failed";
        }
        plist_dict_set_item(out, "Entitlements", ent_copy);
    }
    char *xml = NULL;
    uint32_t size = 0;
    plist_err_t status = plist_to_xml(out, &xml, &size);
    plist_free(out);
    if (status != PLIST_ERR_SUCCESS || !xml || !size) {
        if (xml) plist_mem_free(xml);
        return "serialization failed";
    }
    signal(SIGPIPE, SIG_IGN);
    int sent = fwrite(xml, 1, size, stdout) == size && fflush(stdout) == 0;
    plist_mem_free(xml);
    return sent ? NULL : "pipe write failed";
}

int main(int argc, char **argv) {
    int include_entitlements = 0;
    char requested[43], *actual = NULL;
    const char *ids[] = {"com.jin.englishpod.trancyplayer", NULL};
    idevice_t device = NULL;
    instproxy_client_t client = NULL;
    plist_t options = NULL, result = NULL;
    struct stat output;
    const char *error = "anonymous output pipe required";
    /* On Darwin an anonymous pipe has no filesystem device or directory link. */
    if (fstat(STDOUT_FILENO, &output) || !S_ISFIFO(output.st_mode) ||
        output.st_nlink != 0 || output.st_dev != 0) goto done;
    error = "invalid input";
    if (argc == 2 && strcmp(argv[1], "--entitlements") == 0) {
        include_entitlements = 1;
    } else if (argc != 1) {
        goto done;
    }
    if (!read_udid(requested)) goto done;
    error = "network device unavailable";
    if (idevice_new_with_options(&device, requested, IDEVICE_LOOKUP_NETWORK) != IDEVICE_E_SUCCESS)
        goto done;
    error = "device mismatch";
    if (idevice_get_udid(device, &actual) != IDEVICE_E_SUCCESS ||
        !actual || strcasecmp(requested, actual)) goto done;
    error = "service unavailable";
    if (instproxy_client_start_service(device, &client, "EnglishPod version check") != INSTPROXY_E_SUCCESS)
        goto done;
    error = "lookup failed";
    options = instproxy_client_options_new();
    if (!options) goto done;
    instproxy_client_options_set_return_attributes(options, "CFBundleShortVersionString",
        "CFBundleVersion", "TeamIdentifier", "Entitlements", "IsPlaceholder", NULL);
    if (instproxy_lookup(client, ids, options, &result) != INSTPROXY_E_SUCCESS ||
        !result || plist_get_node_type(result) != PLIST_DICT) goto done;
    plist_t row = plist_dict_get_item(result, ids[0]);
    error = "original app not installed";
    if (!row || plist_get_node_type(row) != PLIST_DICT) goto done;
    plist_t placeholder = plist_dict_get_item(row, "IsPlaceholder");
    if (placeholder && plist_bool_val_is_true(placeholder)) goto done;
    error = emit_identity(row, include_entitlements);
done:
    if (result) plist_free(result);
    if (options) instproxy_client_options_free(options);
    if (client) instproxy_client_free(client);
    if (device) idevice_free(device);
    free(actual);
    if (error) fprintf(stderr, "%s\n", error);
    return error ? EXIT_FAILURE : EXIT_SUCCESS;
}

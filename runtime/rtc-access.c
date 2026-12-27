/* SPDX-License-Identifier: MIT
 * Site policy for a private PipeWireAO core that outlives MediaSession.
 * This module replaces module-access. It never binds a graph or handles data.
 */
#include <errno.h>
#include <stdlib.h>
#include <unistd.h>
#include <pipewire/impl.h>
#include <pipewire/extensions/client-node.h>
#include <systemd/sd-bus.h>

#define UNIT_KEY "pipewireao.rtc.manager.unit"
#define MANAGER "rtc-manager-v1"
#define SYSTEMD "org.freedesktop.systemd1"

struct policy {
    struct spa_hook module_hook, context_hook;
    struct pw_loop *loop;
    struct spa_source *timer;
    sd_bus *bus;
    char *unit;
    struct spa_list requests;
    unsigned pending;
    struct pw_impl_client *manager;
};

struct request {
    struct policy *policy;
    struct pw_impl_client *client;
    struct spa_hook hook;
    struct spa_list link;
    sd_bus_slot *slot;
    uint32_t pid;
};

static void label(struct pw_impl_client *client, const char *name)
{
    struct spa_dict_item item = SPA_DICT_ITEM_INIT(PW_KEY_ACCESS, name);
    pw_impl_client_update_properties(client, &SPA_DICT_INIT(&item, 1));
}

static void finish_query(struct request *r)
{
    if (r->slot) {
        r->slot = sd_bus_slot_unref(r->slot);
        if (--r->policy->pending == 0)
            pw_loop_update_timer(r->policy->loop, r->policy->timer, NULL, NULL, false);
    }
}

static void release(void *data)
{
    struct request *r = data;
    finish_query(r);
    if (r->policy->manager == r->client)
        r->policy->manager = NULL;
    spa_list_remove(&r->link);
    spa_hook_remove(&r->hook);
    free(r);
}

static const struct pw_impl_client_events client_events = {
    PW_VERSION_IMPL_CLIENT_EVENTS, .destroy = release,
};

static void deny(struct pw_impl_client *client)
{
    /* Let sync complete without exposing any registry objects except Core. */
    struct pw_permission core = PW_PERMISSION_INIT(PW_ID_CORE, PW_PERM_R | PW_PERM_X);
    pw_impl_client_update_permissions(client, 1, &core);
}

static int main_pid(sd_bus_message *reply, void *data, sd_bus_error *error)
{
    struct request *r = data;
    uint32_t pid;
    (void)error;
    finish_query(r);
    if (r->policy->manager || sd_bus_message_enter_container(reply, 'v', "u") <= 0 ||
        sd_bus_message_read(reply, "u", &pid) <= 0 || pid != r->pid) {
        deny(r->client);
        release(r);
        return 0;
    }
    r->policy->manager = r->client;
    label(r->client, MANAGER);
    struct pw_permission all = PW_PERMISSION_INIT(PW_ID_ANY, PW_PERM_ALL);
    pw_impl_client_update_permissions(r->client, 1, &all);
    return 0;
}

/* Only during admission. Never block PipeWire waiting for systemd. */
static void dispatch(void *data, uint64_t count)
{
    struct policy *p = data;
    (void)count;
    for (unsigned i = 0; i < 16 && p->pending; i++) {
        int res = sd_bus_process(p->bus, NULL);
        if (res >= 0) {
            if (res == 0)
                break;
            continue;
        }
        struct request *r, *next;
        spa_list_for_each_safe(r, next, &p->requests, link) {
            if (r->slot) {
                deny(r->client);
                release(r);
            }
        }
        break;
    }
}

static bool session_unit(const char *unit)
{
    const char prefix[] = "pipewireao-session@";
    if (!spa_strstartswith(unit, prefix))
        return false;
    const char *name = unit + sizeof(prefix) - 1;
    size_t n = strspn(name, "abcdefghijklmnopqrstuvwxyz0123456789-");
    return n > 0 && n <= 40 && name[0] != '-' && spa_streq(name + n, ".service");
}

static void check_access(void *data, struct pw_impl_client *client)
{
    struct policy *p = data;
    const struct pw_properties *props = pw_impl_client_get_properties(client);
    const char *unit;
    uint32_t uid, pid;
    /* A legacy module loaded first must never leave a wildcard grant in place.
     * A stock access module loaded later will honor the protected access key. */
    if (pw_properties_get(props, PW_KEY_ACCESS)) {
        struct pw_permission none = PW_PERMISSION_INIT(PW_ID_ANY, 0);
        pw_impl_client_update_permissions(client, 1, &none);
        label(client, "rtc-conflict");
        return;
    }
    label(client, "rtc-denied");
    if (pw_properties_fetch_uint32(props, PW_KEY_SEC_UID, &uid) < 0 || uid != geteuid() ||
        pw_properties_fetch_uint32(props, PW_KEY_SEC_PID, &pid) < 0 || !pid ||
        !pw_properties_get(props, PW_KEY_SEC_SOCKET))
        return;

    unit = pw_properties_get(props, UNIT_KEY);
    if (!unit) {
        /* Independent publishers can export their own Nodes before the RTC starts. */
        struct pw_impl_factory *factory =
            pw_context_find_factory(pw_impl_client_get_context(client), PW_CLIENT_NODE_FACTORY);
        if (!factory)
            return;
        struct pw_permission bootstrap[] = {
            PW_PERMISSION_INIT(pw_global_get_id(pw_impl_factory_get_global(factory)), PW_PERM_R),
            PW_PERMISSION_INIT(PW_ID_CORE, PW_PERM_R | PW_PERM_X),
        };
        label(client, "rtc");
        pw_impl_client_update_permissions(client, SPA_N_ELEMENTS(bootstrap), bootstrap);
        return;
    }

    /* The unit name is only a lookup key. Never trust application.process.id. */
    bool expected = spa_streq(unit, p->unit);
    label(client, "rtc-request");
    char *path = NULL;
    if (!expected || p->manager || p->pending >= 8 ||
        sd_bus_path_encode("/org/freedesktop/systemd1/unit", p->unit, &path) < 0)
        return deny(client);
    struct request *r = calloc(1, sizeof(*r));
    sd_bus_message *msg = NULL;
    int res = sd_bus_message_new_method_call(p->bus, &msg, SYSTEMD, path,
                                             "org.freedesktop.DBus.Properties", "Get");
    free(path);
    if (res >= 0)
        res = sd_bus_message_append(msg, "ss", SYSTEMD ".Service", "MainPID");
    if (res >= 0 && r)
        res = sd_bus_call_async(p->bus, &r->slot, msg, main_pid, r, 2000000);
    sd_bus_message_unref(msg);
    if (!r || res < 0) {
        free(r);
        return deny(client);
    }
    r->policy = p;
    r->client = client;
    r->pid = pid;
    spa_list_append(&p->requests, &r->link);
    pw_impl_client_add_listener(client, &r->hook, &client_events, r);
    if (++p->pending == 1) {
        struct timespec interval = { .tv_nsec = 5000000 };
        pw_loop_update_timer(p->loop, p->timer, &interval, &interval, false);
    }
}

static const struct pw_context_events context_events = {
    PW_VERSION_CONTEXT_EVENTS, .check_access = check_access,
};

static void destroy(void *data)
{
    struct policy *p = data;
    struct request *r, *next;
    /* A policy unload must not leave a live privileged connection. */
    if (p->manager)
        pw_impl_client_destroy(p->manager);
    spa_hook_remove(&p->context_hook);
    spa_hook_remove(&p->module_hook);
    spa_list_for_each_safe(r, next, &p->requests, link)
        release(r);
    pw_loop_destroy_source(p->loop, p->timer);
    sd_bus_unref(p->bus);
    free(p->unit);
    free(p);
}

static const struct pw_impl_module_events module_events = {
    PW_VERSION_IMPL_MODULE_EVENTS, .destroy = destroy,
};

static int check_module(void *data, struct pw_global *global)
{
    if (spa_streq(pw_global_get_type(global), PW_TYPE_INTERFACE_Client))
        return -EBUSY;
    if (!spa_streq(pw_global_get_type(global), PW_TYPE_INTERFACE_Module))
        return 0;
    struct pw_impl_module *m = pw_global_get_object(global);
    const char *name = pw_impl_module_get_info(m)->name;
    if (m != data && (spa_streq(name, "libpipewire-module-access") ||
                      spa_streq(name, "libpipewire-module-rtc-access")))
        return -EEXIST;
    return 0;
}

SPA_EXPORT
int pipewire__module_init(struct pw_impl_module *module, const char *args)
{
    struct pw_context *context = pw_impl_module_get_context(module);
    int res = pw_context_for_each_global(context, check_module, module);
    if (res < 0)
        return res;
    struct policy *p = calloc(1, sizeof(*p));
    if (!p)
        return -ENOMEM;
    struct pw_properties *config = args ? pw_properties_new_string(args) : NULL;
    const char *unit = config ? pw_properties_get(config, "manager.unit") : NULL;
    if (unit && session_unit(unit))
        p->unit = strdup(unit);
    if (config)
        pw_properties_free(config);
    if (!p->unit) {
        free(p);
        return -EINVAL;
    }
    res = sd_bus_open_user(&p->bus);
    p->loop = pw_context_get_main_loop(context);
    if (res < 0 || !(p->timer = pw_loop_add_timer(p->loop, dispatch, p))) {
        sd_bus_unref(p->bus);
        free(p->unit);
        free(p);
        return res < 0 ? res : -ENOMEM;
    }
    struct spa_dict_item item = SPA_DICT_ITEM_INIT(UNIT_KEY, p->unit);
    pw_impl_core_update_properties(pw_context_get_default_core(context), &SPA_DICT_INIT(&item, 1));
    spa_list_init(&p->requests);
    pw_impl_module_add_listener(module, &p->module_hook, &module_events, p);
    pw_context_add_listener(context, &p->context_hook, &context_events, p);
    return 0;
}

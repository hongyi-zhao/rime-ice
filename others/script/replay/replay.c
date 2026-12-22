// Replay full-pinyin keys with the actual librime and plugins, offline.
// Run only in an isolated, deployed copy. The input is TSV: keys, target, group.
#define _POSIX_C_SOURCE 200809L
#include <dlfcn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>
#include <rime_api.h>

static long long now_us(void) {
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return t.tv_sec * 1000000LL + t.tv_nsec / 1000;
}

// Only in a test copy. Explicitly choose one result, then measure the same
// input or an alternate spelling. Exclude partial, uncommitted results.
static int rank_of(RimeApi *api, RimeSessionId id, const char *want, int all_pages) {
    RimeCandidateListIterator it = {0};
    int result = 0;
    if (api->candidate_list_begin(id, &it)) {
        for (int i = 1; (all_pages || i <= 60) && api->candidate_list_next(&it); ++i) {
            if (!strcmp(want, it.candidate.text)) { result = i; break; }
        }
        api->candidate_list_end(&it);
    }
    return result;
}

// Never infer success from a highlighted segment. Require the whole commit.
static int select_text(RimeApi *api, RimeSessionId id, int rank, const char *want) {
    if (rank <= 0 || !api->select_candidate(id, (size_t)rank - 1)) return 0;
    RIME_STRUCT(RimeCommit, commit);
    if (!api->get_commit(id, &commit)) return 0;
    int correct = !strcmp(want, commit.text);
    api->free_commit(&commit);
    return correct;
}

static void repeat_choice(RimeApi *api, RimeSessionId id, const char *keys,
                          const char *want, const char *group, const char *next) {
    api->simulate_key_sequence(id, keys);
    int before = rank_of(api, id, want, 0), selected = 0, after = 0;
    if (next || before > 1) selected = select_text(api, id, before, want);
    if (selected) {
        api->clear_composition(id);
        api->simulate_key_sequence(id, next ? next : keys);
        after = rank_of(api, id, want, 0);
    }
    printf("%s\t%d\t%d\t%d\n", group, before, selected, after);
}

int main(int argc, char **argv) {
    int commits = argc == 4 && !strcmp(argv[3], "--commit");
    int repeat = argc == 4 && !strcmp(argv[3], "--repeat");
    int learn = argc == 4 && !strcmp(argv[3], "--learn");
    if ((argc != 3 && !commits && !repeat && !learn) || argv[1][0] != '/' || argv[2][0] != '/' ||
        chdir(argv[1]) || access("build/rime_ice.schema.yaml", R_OK) ||
        !access(".git", F_OK) || !access("installation.yaml", F_OK)) {
        fprintf(stderr, "usage: %s ABSOLUTE_TEST_DIR ABSOLUTE_SHARED_DIR [--commit|--repeat|--learn]\n", argv[0]);
        return 2;
    }
    void *lib = dlopen("librime.so.1", RTLD_NOW | RTLD_GLOBAL);
    if (!lib) { fprintf(stderr, "%s\n", dlerror()); return 1; }
    RimeApi *(*get_api)(void) = dlsym(lib, "rime_get_api");
    if (!get_api) return 1;
    RimeApi *api = get_api();
    RIME_STRUCT(RimeTraits, traits);
    const char *modules[] = {"default", "plugins", NULL};
    traits.app_name = "rime.replay";
    traits.modules = modules;
    traits.user_data_dir = argv[1];
    traits.shared_data_dir = argv[2];
    traits.min_log_level = 2;
    traits.log_dir = "";
    api->setup(&traits);
    api->initialize(&traits);
    RimeSessionId id = api->create_session();
    if (!id || !api->select_schema(id, "rime_ice")) return 1;
    RIME_STRUCT(RimeStatus, status);
    if (!api->get_status(id, &status) || strcmp(status.schema_id, "rime_ice")) return 1;
    api->free_status(&status);
    api->set_option(id, "ascii_mode", 0);
    fprintf(stderr, "librime %s, rime_ice\n", api->get_version());
    char *line = NULL;
    const int depth = getenv("REPLAY_DEPTH") ? atoi(getenv("REPLAY_DEPTH")) : 0;
    size_t n = 0;
    int rc = 0;
    while (getline(&line, &n, stdin) >= 0) {
        line[strcspn(line, "\r\n")] = 0;
        if (!*line || *line == '#') continue;
        api->clear_composition(id);
        if (learn && line[0] == '{') {
            if (!strcmp(line, "{Private}") || !strcmp(line, "{Normal}")) {
                api->set_option(id, "incognito", !strcmp(line, "{Private}"));
                continue;
            }
            if (!strcmp(line, "{Period}")) {
                RIME_STRUCT(RimeCommit, mark);
                api->process_key(id, '.', 0);
                if (!api->get_commit(id, &mark)) { rc = 1; break; }
                api->free_commit(&mark);
                continue;
            }
            // The editor handles these keys between commits. Send both events to Rime.
            int key;
            if (!strcmp(line, "{Return}")) key = 0xff0d;
            else if (!strcmp(line, "{KP_Enter}")) key = 0xff8d;
            else if (!strcmp(line, "{BackSpace}")) key = 0xff08;
            else { rc = 2; break; }
            api->process_key(id, key, 0);
            api->process_key(id, key, 1 << 30);  // kReleaseMask
            continue;
        }
        if (commits) {
            RIME_STRUCT(RimeCommit, commit);
            api->simulate_key_sequence(id, line);
            if (api->get_commit(id, &commit)) {
                printf("commit: %s\n", commit.text);
                api->free_commit(&commit);
            } else {
                puts("no commit");
            }
            continue;
        }
        char *keys = strtok(line, "\t");
        char *want = strtok(NULL, "\t");
        char *group = strtok(NULL, "\t");
        if (!keys || !want || !group ||
            strspn(keys, "abcdefghijklmnopqrstuvwxyz'") != strlen(keys)) {
            fprintf(stderr, "invalid replay row\n");
            rc = 2;
            break;
        }
        if (learn) {
            // Keep this session alive across separate commits and queries.
            // Only the supplementary spelling check follows a rare character
            // beyond the regular 60 candidates. Keep all ranking limits unchanged.
            int all_pages = !strcmp(group, "select_all");
            int choose = all_pages || !strcmp(group, "select");
            if (!choose && strcmp(group, "peek")) { rc = 2; break; }
            api->simulate_key_sequence(id, keys);
            int rank = rank_of(api, id, want, all_pages);
            printf("%s\t%d\t%d\n", group, rank, choose && select_text(api, id, rank, want));
            continue;
        }
        if (repeat) {
            char *next = strtok(NULL, "\t");
            if (next && (strspn(next, "abcdefghijklmnopqrstuvwxyz'") != strlen(next))) {
                fprintf(stderr, "invalid alternate spelling\n");
                rc = 2;
                break;
            }
            repeat_choice(api, id, keys, want, group, next);
            continue;
        }
        printf("%s\t%s\t%s\t", keys, want, group);
        for (const char *p = keys; *p; ++p) {
            long long t = now_us();
            api->process_key(id, *p, 0);
            RIME_STRUCT(RimeContext, ctx);
            if (!api->get_context(id, &ctx)) { rc = 1; break; }
            printf("%s%lld", p == keys ? "" : ",", now_us() - t);
            if (!p[1] && depth <= 0) {
                for (int i = 0; i < ctx.menu.num_candidates; i++)
                    printf("\t%s", ctx.menu.candidates[i].text);
            }
            api->free_context(&ctx);
        }
        if (depth > 0) {
            RimeCandidateListIterator it = {0};
            if (api->candidate_list_begin(id, &it)) {
                for (int i = 0; i < depth && api->candidate_list_next(&it); ++i)
                    printf("\t%s", it.candidate.text);
                api->candidate_list_end(&it);
            }
        }
        putchar('\n');
        if (rc) break;
    }
    free(line);
    api->clear_composition(id);
    api->destroy_session(id);
    api->finalize();
    return rc || ferror(stdin) || ferror(stdout);
}

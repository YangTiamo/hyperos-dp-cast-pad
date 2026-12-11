/*
 * dp_layout_sync - HyperOS 4.0 Phone <-> Pad Unified Launcher Layout Synchronizer
 *
 * Usage:
 *   dp_layout_sync <src_db> <dst_db> <target_cols> <target_rows>
 *
 * Syncs ALL Hotseat/Dock icons, Folders (including 2x2 big folders), Folder children,
 * and loose Workspace apps/shortcuts from <src_db> into <dst_db> in exact reading order
 * (screenOrder, cellY, cellX), while preserving <dst_db>'s native widgets and flowing
 * items cleanly into <target_cols> x <target_rows> pages with zero overlap.
 */

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#include "sqlite3.h"

#define MAX_COLS    16
#define MAX_ROWS    16
#define MAX_SCREENS 64
#define MAX_FAV_COLS 64

typedef struct {
    int col_count;
    sqlite3_value *vals[MAX_FAV_COLS];
} RowData;

typedef struct {
    RowData *items;
    int count;
    int cap;
} RowList;

typedef struct {
    RowData header;
    int is_folder;
    int64_t orig_id;
    int spanX;
    int spanY;
    RowList children;
} WorkspaceEntry;

typedef struct {
    WorkspaceEntry *items;
    int count;
    int cap;
} EntryList;

static void rowlist_push(RowList *list, const RowData *r) {
    if (list->count >= list->cap) {
        list->cap = list->cap ? list->cap * 2 : 32;
        list->items = (RowData *)realloc(list->items, (size_t)list->cap * sizeof(RowData));
    }
    list->items[list->count++] = *r;
}

static void rowdata_free(RowData *r) {
    for (int i = 0; i < r->col_count; i++) {
        if (r->vals[i]) {
            sqlite3_value_free(r->vals[i]);
            r->vals[i] = NULL;
        }
    }
}

static void rowlist_free(RowList *list) {
    for (int i = 0; i < list->count; i++) rowdata_free(&list->items[i]);
    free(list->items);
    list->items = NULL;
    list->count = list->cap = 0;
}

static void entrylist_push(EntryList *list, const WorkspaceEntry *e) {
    if (list->count >= list->cap) {
        list->cap = list->cap ? list->cap * 2 : 32;
        list->items = (WorkspaceEntry *)realloc(list->items, (size_t)list->cap * sizeof(WorkspaceEntry));
    }
    list->items[list->count++] = *e;
}

static void entrylist_free(EntryList *list) {
    for (int i = 0; i < list->count; i++) {
        rowdata_free(&list->items[i].header);
        rowlist_free(&list->items[i].children);
    }
    free(list->items);
    list->items = NULL;
    list->count = list->cap = 0;
}

static int exec_sql(sqlite3 *db, const char *sql) {
    char *err = NULL;
    int rc = sqlite3_exec(db, sql, NULL, NULL, &err);
    if (rc != SQLITE_OK) {
        fprintf(stderr, "SQL error (%d): %s\n  SQL: %s\n", rc, err ? err : "", sql);
        sqlite3_free(err);
    }
    return rc;
}

static int query_int(sqlite3 *db, const char *sql, int defval) {
    sqlite3_stmt *st = NULL;
    int val = defval;
    if (sqlite3_prepare_v2(db, sql, -1, &st, NULL) == SQLITE_OK) {
        if (sqlite3_step(st) == SQLITE_ROW && sqlite3_column_type(st, 0) != SQLITE_NULL) {
            val = sqlite3_column_int(st, 0);
        }
        sqlite3_finalize(st);
    }
    return val;
}

static int get_table_columns(sqlite3 *db, const char *table, char cols[MAX_FAV_COLS][64]) {
    char sql[128];
    snprintf(sql, sizeof(sql), "PRAGMA table_info(%s)", table);
    sqlite3_stmt *st = NULL;
    int n = 0;
    if (sqlite3_prepare_v2(db, sql, -1, &st, NULL) != SQLITE_OK) return 0;
    while (sqlite3_step(st) == SQLITE_ROW && n < MAX_FAV_COLS) {
        const unsigned char *name = sqlite3_column_text(st, 1);
        if (name) {
            snprintf(cols[n], 64, "%s", (const char *)name);
            n++;
        }
    }
    sqlite3_finalize(st);
    return n;
}

static int col_index(char cols[MAX_FAV_COLS][64], int n, const char *name) {
    for (int i = 0; i < n; i++) {
        if (strcmp(cols[i], name) == 0) return i;
    }
    return -1;
}

static void capture_row(sqlite3_stmt *st, int n_cols, RowData *out) {
    out->col_count = n_cols;
    for (int i = 0; i < n_cols; i++) {
        sqlite3_value *v = sqlite3_column_value(st, i);
        out->vals[i] = v ? sqlite3_value_dup(v) : NULL;
    }
}

static int ensure_dst_schema(sqlite3 *src, sqlite3 *dst) {
    int has_fav = query_int(dst, "SELECT COUNT(*) FROM sqlite_master WHERE type='table' AND name='favorites'", 0);
    int has_scr = query_int(dst, "SELECT COUNT(*) FROM sqlite_master WHERE type='table' AND name='screens'", 0);
    if (has_fav && has_scr) return SQLITE_OK;

    sqlite3_stmt *st = NULL;
    if (sqlite3_prepare_v2(src, "SELECT sql FROM sqlite_master WHERE type='table' AND name IN ('favorites','screens') AND sql IS NOT NULL", -1, &st, NULL) != SQLITE_OK) {
        return SQLITE_ERROR;
    }
    while (sqlite3_step(st) == SQLITE_ROW) {
        const char *ddl = (const char *)sqlite3_column_text(st, 0);
        if (ddl && exec_sql(dst, ddl) != SQLITE_OK) {
            sqlite3_finalize(st);
            return SQLITE_ERROR;
        }
    }
    sqlite3_finalize(st);

    int uver = query_int(src, "PRAGMA user_version", 62);
    char uv_sql[64];
    snprintf(uv_sql, sizeof(uv_sql), "PRAGMA user_version = %d", uver);
    return exec_sql(dst, uv_sql);
}

static int find_free_slot(
    unsigned char occ[MAX_SCREENS][MAX_ROWS][MAX_COLS],
    int cols, int rows,
    int spanX, int spanY,
    int *out_scr, int *out_x, int *out_y
) {
    if (spanX < 1) spanX = 1;
    if (spanY < 1) spanY = 1;
    if (spanX > cols) spanX = cols;
    if (spanY > rows) spanY = rows;

    for (int s = 0; s < MAX_SCREENS; s++) {
        for (int y = 0; y <= rows - spanY; y++) {
            for (int x = 0; x <= cols - spanX; x++) {
                int ok = 1;
                for (int dy = 0; dy < spanY && ok; dy++) {
                    for (int dx = 0; dx < spanX; dx++) {
                        if (occ[s][y + dy][x + dx]) {
                            ok = 0;
                            break;
                        }
                    }
                }
                if (ok) {
                    for (int dy = 0; dy < spanY; dy++) {
                        for (int dx = 0; dx < spanX; dx++) {
                            occ[s][y + dy][x + dx] = 1;
                        }
                    }
                    *out_scr = s;
                    *out_x = x;
                    *out_y = y;
                    return 1;
                }
            }
        }
    }
    return 0;
}

static int insert_row_override(
    sqlite3_stmt *ins,
    const RowData *r,
    int n_cols,
    int idx_id, int idx_container, int idx_screen, int idx_cx, int idx_cy, int idx_sx, int idx_sy,
    int64_t new_id, int64_t new_container, int new_screen, int new_cx, int new_cy, int new_sx, int new_sy
) {
    sqlite3_reset(ins);
    sqlite3_clear_bindings(ins);
    for (int i = 0; i < n_cols; i++) {
        int b = i + 1;
        if (i == idx_id) {
            sqlite3_bind_int64(ins, b, new_id);
        } else if (i == idx_container) {
            sqlite3_bind_int64(ins, b, new_container);
        } else if (i == idx_screen) {
            sqlite3_bind_int(ins, b, new_screen);
        } else if (i == idx_cx) {
            sqlite3_bind_int(ins, b, new_cx);
        } else if (i == idx_cy) {
            sqlite3_bind_int(ins, b, new_cy);
        } else if (i == idx_sx) {
            sqlite3_bind_int(ins, b, new_sx);
        } else if (i == idx_sy) {
            sqlite3_bind_int(ins, b, new_sy);
        } else if (r->vals[i]) {
            sqlite3_bind_value(ins, b, r->vals[i]);
        } else {
            sqlite3_bind_null(ins, b);
        }
    }
    int rc = sqlite3_step(ins);
    return (rc == SQLITE_DONE) ? SQLITE_OK : rc;
}

int main(int argc, char **argv) {
    if (argc < 5) {
        fprintf(stderr, "Usage: %s <src_db> <dst_db> <target_cols> <target_rows>\n", argv[0]);
        return 2;
    }

    const char *src_path = argv[1];
    const char *dst_path = argv[2];
    int target_cols = atoi(argv[3]);
    int target_rows = atoi(argv[4]);
    if (target_cols < 2 || target_cols > MAX_COLS || target_rows < 2 || target_rows > MAX_ROWS) {
        fprintf(stderr, "Invalid target grid: %dx%d\n", target_cols, target_rows);
        return 2;
    }

    sqlite3 *src = NULL, *dst = NULL;
    if (sqlite3_open_v2(src_path, &src, SQLITE_OPEN_READWRITE, NULL) != SQLITE_OK) {
        /* Fallback to read-only if path is not writable */
        if (sqlite3_open_v2(src_path, &src, SQLITE_OPEN_READONLY, NULL) != SQLITE_OK) {
            fprintf(stderr, "Failed to open src_db %s: %s\n", src_path, src ? sqlite3_errmsg(src) : "OOM");
            if (src) sqlite3_close(src);
            return 1;
        }
    }

    int src_app_cnt = query_int(src, "SELECT COUNT(*) FROM favorites WHERE itemType IN (0, 1)", 0);
    if (src_app_cnt < 5) {
        fprintf(stderr, "Refusing to sync from empty/tiny src_db (apps=%d)\n", src_app_cnt);
        sqlite3_close(src);
        return 3;
    }

    if (sqlite3_open_v2(dst_path, &dst, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, NULL) != SQLITE_OK) {
        fprintf(stderr, "Failed to open dst_db %s: %s\n", dst_path, dst ? sqlite3_errmsg(dst) : "OOM");
        sqlite3_close(src);
        if (dst) sqlite3_close(dst);
        return 1;
    }

    sqlite3_busy_timeout(src, 3000);
    sqlite3_busy_timeout(dst, 3000);

    if (ensure_dst_schema(src, dst) != SQLITE_OK) {
        fprintf(stderr, "Failed to ensure dst schema\n");
        sqlite3_close(src);
        sqlite3_close(dst);
        return 1;
    }

    /* Compute common column list between src.favorites and dst.favorites */
    char src_cols[MAX_FAV_COLS][64], dst_cols[MAX_FAV_COLS][64], common[MAX_FAV_COLS][64];
    int n_src = get_table_columns(src, "favorites", src_cols);
    int n_dst = get_table_columns(dst, "favorites", dst_cols);
    int n_common = 0;
    for (int i = 0; i < n_src; i++) {
        if (col_index(dst_cols, n_dst, src_cols[i]) >= 0) {
            snprintf(common[n_common++], 64, "%s", src_cols[i]);
        }
    }

    int idx_id        = col_index(common, n_common, "_id");
    int idx_container = col_index(common, n_common, "container");
    int idx_screen    = col_index(common, n_common, "screen");
    int idx_cx        = col_index(common, n_common, "cellX");
    int idx_cy        = col_index(common, n_common, "cellY");
    int idx_sx        = col_index(common, n_common, "spanX");
    int idx_sy        = col_index(common, n_common, "spanY");
    int idx_type      = col_index(common, n_common, "itemType");
    if (idx_id < 0 || idx_container < 0 || idx_screen < 0 || idx_cx < 0 || idx_cy < 0 || idx_sx < 0 || idx_sy < 0 || idx_type < 0) {
        fprintf(stderr, "Missing required columns in favorites\n");
        sqlite3_close(src);
        sqlite3_close(dst);
        return 1;
    }

    /* Build SELECT column list prefixed with f. and bare INSERT column list */
    char sel_cols[2048] = {0};
    char ins_cols[2048] = {0};
    char ins_ph[512]    = {0};
    for (int i = 0; i < n_common; i++) {
        if (i > 0) {
            strcat(sel_cols, ", ");
            strcat(ins_cols, ", ");
            strcat(ins_ph,   ", ");
        }
        strcat(sel_cols, "f.");
        strcat(sel_cols, common[i]);
        strcat(ins_cols, common[i]);
        strcat(ins_ph,   "?");
    }

    /* 1. Read Hotseat items from src */
    RowList hotseat = {0};
    {
        char sql[2560];
        snprintf(sql, sizeof(sql),
            "SELECT %s FROM favorites f WHERE f.container = -101 AND f.itemType IN (0, 1) ORDER BY f.cellX ASC, f._id ASC",
            sel_cols);
        sqlite3_stmt *st = NULL;
        if (sqlite3_prepare_v2(src, sql, -1, &st, NULL) != SQLITE_OK) {
            fprintf(stderr, "Prepare hotseat failed: %s\n", sqlite3_errmsg(src));
            sqlite3_close(src); sqlite3_close(dst); return 1;
        }
        while (sqlite3_step(st) == SQLITE_ROW) {
            RowData r = {0};
            capture_row(st, n_common, &r);
            rowlist_push(&hotseat, &r);
        }
        sqlite3_finalize(st);
    }

    /* 2. Read top-level workspace items (folders + loose apps) in reading order */
    EntryList entries = {0};
    {
        char sql[2560];
        snprintf(sql, sizeof(sql),
            "SELECT %s FROM favorites f "
            "LEFT JOIN screens s ON f.screen = s._id "
            "WHERE f.container = -100 AND f.itemType IN (0, 1, 2, 21) "
            "ORDER BY COALESCE(s.screenOrder, 9999) ASC, f.screen ASC, f.cellY ASC, f.cellX ASC, f._id ASC",
            sel_cols);
        sqlite3_stmt *st = NULL;
        if (sqlite3_prepare_v2(src, sql, -1, &st, NULL) != SQLITE_OK) {
            fprintf(stderr, "Prepare workspace failed: %s\n", sqlite3_errmsg(src));
            rowlist_free(&hotseat); sqlite3_close(src); sqlite3_close(dst); return 1;
        }
        while (sqlite3_step(st) == SQLITE_ROW) {
            WorkspaceEntry e;
            memset(&e, 0, sizeof(e));
            capture_row(st, n_common, &e.header);
            int itype = sqlite3_column_int(st, idx_type);
            e.is_folder = (itype == 2 || itype == 21);
            e.orig_id   = sqlite3_column_int64(st, idx_id);
            e.spanX     = sqlite3_column_int(st, idx_sx);
            e.spanY     = sqlite3_column_int(st, idx_sy);
            if (e.spanX < 1) e.spanX = 1;
            if (e.spanY < 1) e.spanY = 1;
            entrylist_push(&entries, &e);
        }
        sqlite3_finalize(st);
    }

    /* 3. For each folder, load all its children in cellX order */
    {
        char sql[2560];
        snprintf(sql, sizeof(sql),
            "SELECT %s FROM favorites f WHERE f.container = ? ORDER BY f.cellX ASC, f.cellY ASC, f._id ASC",
            sel_cols);
        sqlite3_stmt *st = NULL;
        if (sqlite3_prepare_v2(src, sql, -1, &st, NULL) != SQLITE_OK) {
            fprintf(stderr, "Prepare children failed: %s\n", sqlite3_errmsg(src));
            rowlist_free(&hotseat); entrylist_free(&entries); sqlite3_close(src); sqlite3_close(dst); return 1;
        }
        for (int i = 0; i < entries.count; i++) {
            if (!entries.items[i].is_folder) continue;
            sqlite3_reset(st);
            sqlite3_bind_int64(st, 1, entries.items[i].orig_id);
            while (sqlite3_step(st) == SQLITE_ROW) {
                RowData r = {0};
                capture_row(st, n_common, &r);
                rowlist_push(&entries.items[i].children, &r);
            }
        }
        sqlite3_finalize(st);
    }

    /* Done reading src */
    sqlite3_close(src);
    src = NULL;

    /* 4. Update dst inside a single atomic transaction */
    if (exec_sql(dst, "BEGIN IMMEDIATE") != SQLITE_OK) {
        rowlist_free(&hotseat); entrylist_free(&entries); sqlite3_close(dst); return 1;
    }

    /* Inspect existing widgets in dst and mark their cells occupied */
    unsigned char occ[MAX_SCREENS][MAX_ROWS][MAX_COLS];
    memset(occ, 0, sizeof(occ));
    int max_screen_used = 0;

    {
        /* Map existing dst screen._id -> 0-based order index */
        int64_t scr_ids[MAX_SCREENS];
        int n_scr = 0;
        sqlite3_stmt *st = NULL;
        if (sqlite3_prepare_v2(dst, "SELECT _id FROM screens ORDER BY screenOrder ASC, _id ASC", -1, &st, NULL) == SQLITE_OK) {
            while (sqlite3_step(st) == SQLITE_ROW && n_scr < MAX_SCREENS) {
                scr_ids[n_scr++] = sqlite3_column_int64(st, 0);
            }
            sqlite3_finalize(st);
        }

        /* Remap any widget screen to contiguous 1..N and mark cells occupied */
        sqlite3_stmt *wst = NULL;
        if (sqlite3_prepare_v2(dst,
            "SELECT _id, screen, cellX, cellY, spanX, spanY FROM favorites WHERE container = -100 AND itemType NOT IN (0, 1, 2, 21)",
            -1, &wst, NULL) == SQLITE_OK) {
            while (sqlite3_step(wst) == SQLITE_ROW) {
                int64_t wid = sqlite3_column_int64(wst, 0);
                int64_t wscr = sqlite3_column_int64(wst, 1);
                int wx = sqlite3_column_int(wst, 2);
                int wy = sqlite3_column_int(wst, 3);
                int wsx = sqlite3_column_int(wst, 4);
                int wsy = sqlite3_column_int(wst, 5);
                if (wsx < 1) wsx = 1;
                if (wsy < 1) wsy = 1;
                int sidx = 0;
                for (int k = 0; k < n_scr; k++) {
                    if (scr_ids[k] == wscr) { sidx = k; break; }
                }
                if (sidx >= MAX_SCREENS) sidx = 0;
                if (sidx > max_screen_used) max_screen_used = sidx;

                /* Update widget screen to normalized sidx+1 if needed */
                if (wscr != sidx + 1) {
                    char usql[128];
                    snprintf(usql, sizeof(usql), "UPDATE favorites SET screen = %d WHERE _id = %lld", sidx + 1, (long long)wid);
                    exec_sql(dst, usql);
                }

                for (int dy = 0; dy < wsy; dy++) {
                    int cy = wy + dy;
                    if (cy < 0 || cy >= target_rows) continue;
                    /* Reserve full row width for wide header widgets (e.g. 4x2 clock on 5x9 phone) */
                    if (wy == 0 && wsx >= target_cols - 1) {
                        for (int cx = 0; cx < target_cols; cx++) occ[sidx][cy][cx] = 1;
                    } else {
                        for (int dx = 0; dx < wsx; dx++) {
                            int cx = wx + dx;
                            if (cx >= 0 && cx < target_cols) occ[sidx][cy][cx] = 1;
                        }
                    }
                }
            }
            sqlite3_finalize(wst);
        }
    }

    /* Delete all non-widget items in dst (hotseat + folders + apps + shortcuts) */
    if (exec_sql(dst, "DELETE FROM favorites WHERE itemType IN (0, 1, 2, 21)") != SQLITE_OK) {
        exec_sql(dst, "ROLLBACK");
        rowlist_free(&hotseat); entrylist_free(&entries); sqlite3_close(dst); return 1;
    }

    int64_t max_widget_id = query_int(dst, "SELECT COALESCE(MAX(_id), 0) FROM favorites", 0);
    int64_t next_id = (max_widget_id >= 900) ? (max_widget_id + 100) : 1000;

    char ins_sql[3072];
    snprintf(ins_sql, sizeof(ins_sql), "INSERT INTO favorites (%s) VALUES (%s)", ins_cols, ins_ph);
    sqlite3_stmt *ins = NULL;
    if (sqlite3_prepare_v2(dst, ins_sql, -1, &ins, NULL) != SQLITE_OK) {
        fprintf(stderr, "Prepare insert failed: %s\n", sqlite3_errmsg(dst));
        exec_sql(dst, "ROLLBACK");
        rowlist_free(&hotseat); entrylist_free(&entries); sqlite3_close(dst); return 1;
    }

    int synced_hotseat = 0, synced_folders = 0, synced_apps = 0;

    /* Insert Hotseat items */
    for (int i = 0; i < hotseat.count; i++) {
        int64_t nid = next_id++;
        if (insert_row_override(ins, &hotseat.items[i], n_common,
                idx_id, idx_container, idx_screen, idx_cx, idx_cy, idx_sx, idx_sy,
                nid, -101, 0, i, 0, 1, 1) != SQLITE_OK) {
            fprintf(stderr, "Insert hotseat failed: %s\n", sqlite3_errmsg(dst));
            sqlite3_finalize(ins); exec_sql(dst, "ROLLBACK");
            rowlist_free(&hotseat); entrylist_free(&entries); sqlite3_close(dst); return 1;
        }
        synced_hotseat++;
    }

    /* Insert Folders & Workspace Apps */
    for (int i = 0; i < entries.count; i++) {
        WorkspaceEntry *e = &entries.items[i];
        if (e->is_folder && e->children.count == 0) continue; /* skip empty folders */

        int sx = e->spanX, sy = e->spanY;
        if (sx > target_cols) sx = target_cols;
        if (sy > target_rows) sy = target_rows;

        int scr = 0, cx = 0, cy = 0;
        if (!find_free_slot(occ, target_cols, target_rows, sx, sy, &scr, &cx, &cy)) {
            fprintf(stderr, "No free slot for item %d\n", i);
            continue;
        }
        if (scr > max_screen_used) max_screen_used = scr;

        int64_t nid = next_id++;
        if (insert_row_override(ins, &e->header, n_common,
                idx_id, idx_container, idx_screen, idx_cx, idx_cy, idx_sx, idx_sy,
                nid, -100, scr + 1, cx, cy, sx, sy) != SQLITE_OK) {
            fprintf(stderr, "Insert workspace item failed: %s\n", sqlite3_errmsg(dst));
            sqlite3_finalize(ins); exec_sql(dst, "ROLLBACK");
            rowlist_free(&hotseat); entrylist_free(&entries); sqlite3_close(dst); return 1;
        }

        if (e->is_folder) {
            synced_folders++;
            for (int c = 0; c < e->children.count; c++) {
                int64_t cid = next_id++;
                if (insert_row_override(ins, &e->children.items[c], n_common,
                        idx_id, idx_container, idx_screen, idx_cx, idx_cy, idx_sx, idx_sy,
                        cid, nid, -1, c, 0, 1, 1) != SQLITE_OK) {
                    fprintf(stderr, "Insert folder child failed: %s\n", sqlite3_errmsg(dst));
                    sqlite3_finalize(ins); exec_sql(dst, "ROLLBACK");
                    rowlist_free(&hotseat); entrylist_free(&entries); sqlite3_close(dst); return 1;
                }
                synced_apps++;
            }
        } else {
            synced_apps++;
        }
    }

    sqlite3_finalize(ins);

    /* Rebuild screens table cleanly (1 .. max_screen_used+1) */
    if (exec_sql(dst, "DELETE FROM screens") != SQLITE_OK) {
        exec_sql(dst, "ROLLBACK");
        rowlist_free(&hotseat); entrylist_free(&entries); sqlite3_close(dst); return 1;
    }
    for (int s = 0; s <= max_screen_used; s++) {
        char ssql[128];
        snprintf(ssql, sizeof(ssql),
            "INSERT INTO screens (_id, title, screenOrder, screenType) VALUES (%d, NULL, %d, 0)",
            s + 1, s);
        if (exec_sql(dst, ssql) != SQLITE_OK) {
            exec_sql(dst, "ROLLBACK");
            rowlist_free(&hotseat); entrylist_free(&entries); sqlite3_close(dst); return 1;
        }
    }

    if (exec_sql(dst, "COMMIT") != SQLITE_OK) {
        rowlist_free(&hotseat); entrylist_free(&entries); sqlite3_close(dst); return 1;
    }

    /* Checkpoint WAL & switch to clean single-file DELETE mode */
    exec_sql(dst, "PRAGMA wal_checkpoint(TRUNCATE)");
    exec_sql(dst, "PRAGMA journal_mode=DELETE");

    rowlist_free(&hotseat);
    entrylist_free(&entries);
    sqlite3_close(dst);

    printf("SYNC_OK grid=%dx%d screens=%d hotseat=%d folders=%d apps=%d\n",
           target_cols, target_rows, max_screen_used + 1, synced_hotseat, synced_folders, synced_apps);
    return 0;
}

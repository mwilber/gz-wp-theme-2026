#!/bin/bash
# promote-dev-to-prod.sh: copy greenzeta.com CONTENT from dev to prod.
# Run ONLY from Matt's Mac, by hand, each time something on dev is ready to go live.
# All data passes through the Mac; neither server gets credentials for the other.
#
# Usage: scripts/promote-dev-to-prod.sh [--dry-run] [--prune]
#   --dry-run  preflight + summary of what would go live, then stop. Changes nothing.
#   --prune    also delete files in prod uploads that no longer exist on dev
#              (asks you to type "prune" first). Default is additive only.
#
# Copies: posts, postmeta, terms, term_taxonomy, term_relationships, termmeta,
#         options, and new/changed files in wp-content/uploads.
# Never copies: users, usermeta, comments, commentmeta, links, plugin/theme files.
# Keeps prod's own: siteurl, home, blog_public (search visibility), admin_email, cron, recovery/update state,
#         db_version, and prod's prefix-named options (<prodprefix>user_roles etc.).
#
# Written for the Mac's /bin/bash 3.2 (no associative arrays, mapfile, ${x,,}).
set -euo pipefail

# ---- Settings: VERIFY THESE before the first real run ----
DEV_SSH="${DEV_SSH:-gz-dev}"                      # SSH alias on the Mac
PROD_SSH="${PROD_SSH:-gz-prod}"                   # SSH alias on the Mac
DEV_PATH="${DEV_PATH:-~/dev.greenzeta.com}"       # WordPress folder on dev
PROD_PATH="${PROD_PATH:-~/prod.greenzeta.com}"    # WordPress folder on prod
DEV_URL="${DEV_URL:-https://dev.greenzeta.com}"
PROD_URL="${PROD_URL:-https://prod.greenzeta.com}" # after switchover: https://greenzeta.com
# ----------------------------------------------------------
STATE_DIR="${GZ_PROMOTE_STATE:-${HOME}/.gz-promote}"
LAST_PUSH_FILE="${STATE_DIR}/last-push"
CACHE_DIR="${STATE_DIR}/uploads-cache"
BACKUP_DIR='~/db-backups'                          # on prod, outside the web root
KEEP_BACKUPS=10
AUTHOR_LOGIN="mwilber"                            # prod author used for the fix command
CONTENT_TYPES="'post','page','update','portfolio','project'"
# Prod options kept across the push (never overwritten by dev's values).
# Plus every prod option whose name starts with prod's table prefix (see below).
KEEP_OPTIONS="siteurl home blog_public admin_email new_admin_email cron db_version initial_db_version recovery_keys recovery_mode_email_last_sent auto_core_update_notified core_updater.lock auto_updater.lock auth_key secure_auth_key logged_in_key nonce_key auth_salt secure_auth_salt logged_in_salt nonce_salt"
# Executable / server-config files never copied from uploads.
EXEC_EXTS="php php3 php4 php5 php7 php8 phar phtml pht phps cgi pl py sh bash shtml"

DRY_RUN=0; PRUNE=0
# Bash 3.2 treats an empty "$@" as unset under nounset; check the count first.
while (( $# > 0 )); do
  arg="$1"
  shift
  case "${arg}" in
    --dry-run) DRY_RUN=1 ;;
    --prune) PRUNE=1 ;;
    -h|--help) sed -n '2,16p' "${0}"; exit 0 ;;
    *) echo "Unknown option: ${arg} (try --help)" >&2; exit 2 ;;
  esac
done

# Reuse one SSH connection per server for the whole run. DreamHost throttles bursts of new
# SSH logins, and this script makes dozens of calls.
SSH_OPTS=(-o BatchMode=yes -o ConnectTimeout=15 -o ControlMaster=auto -o "ControlPath=${HOME}/.ssh/gzp-%C" -o ControlPersist=300)
WORK=""; BACKUP_FILE=""; CHANGED=0; STEP="starting"; ROLLBACK=""

die() {
  echo "ERROR: $*" >&2
  if (( CHANGED )); then
    echo "Prod's database may be partly updated. To roll it back, run:" >&2
    echo "  $ROLLBACK" >&2
    echo "The last-push time was NOT updated." >&2
  fi
  exit 1
}
say() { printf "%s\n" "$*"; }

# Paths on the servers.
remote_path() {  # for "cd" on the server: ~/x -> ${HOME}/x
  case "${1}" in
    "~"|"~/") printf '%s' '${HOME}' ;;
    "~/"*) printf '%s/%s' '${HOME}' "${1#\~/}" ;;
    *) printf '%s' "${1}" ;;
  esac
}
rsync_path() {   # for rsync host:path: ~/x -> x (relative to the login home)
  case "${1}" in
    "~") printf '.' ;;
    "~/"*) printf '%s' "${1#\~/}" ;;
    *) printf '%s' "${1}" ;;
  esac
}
DEV_RPATH="$(remote_path "${DEV_PATH}")"
PROD_RPATH="$(remote_path "${PROD_PATH}")"

dev_ssh()  { ssh "${SSH_OPTS[@]}" "${DEV_SSH}"  "${@}"; }
prod_ssh() { ssh "${SSH_OPTS[@]}" "${PROD_SSH}" "${@}"; }
dev_wp()   { dev_ssh  "cd \"${DEV_RPATH}\" && wp ${*}"; }
prod_wp()  { prod_ssh "cd \"${PROD_RPATH}\" && wp ${*}"; }

# Run SQL (stdin) on a server through wp db query, base64 so quoting never bites.
sql_on() {  # ${1} = dev|prod, stdin = SQL; prints tab-separated rows without header
  local b64; b64="$(base64 | tr -d '\n')"
  if [[ "${1}" == dev ]]; then
    dev_ssh "cd \"${DEV_RPATH}\" && echo '${b64}' | base64 -d | wp db query --skip-column-names"
  else
    prod_ssh "cd \"${PROD_RPATH}\" && echo '${b64}' | base64 -d | wp db query --skip-column-names"
  fi
}

cleanup() {
  [[ -n "${WORK}" && -d "${WORK}" ]] && rm -rf "${WORK}"
  ssh "${SSH_OPTS[@]}" -O exit "${DEV_SSH}"  >/dev/null 2>&1 || true
  ssh "${SSH_OPTS[@]}" -O exit "${PROD_SSH}" >/dev/null 2>&1 || true
  return 0
}
on_error() {
  local rc=${?}
  trap - ERR
  echo >&2
  echo "FAILED during: ${STEP} (exit ${rc})" >&2
  if (( CHANGED )); then
    echo "Prod's database may be partly updated. To roll it back, run:" >&2
    echo "  ${ROLLBACK}" >&2
    echo "Uploads copied so far are harmless leftovers; the next push finishes them." >&2
    echo "The last-push time was NOT updated." >&2
  fi
  exit "${rc}"
}
trap cleanup EXIT
trap on_error ERR

restore_backup() {  # automatic rollback (admin-access check failed)
  prod_ssh "cd \"${PROD_RPATH}\" && gunzip -c ${BACKUP_FILE} | wp db import - && wp cache flush && wp rewrite flush"
}

# ---------------------------------------------------------------- preflight
STEP="preflight"
for t in ssh gzip gunzip rsync base64 awk sed; do command -v "${t}" >/dev/null || die "${t} not found on this Mac"; done
DEV_URL="${DEV_URL%/}"; PROD_URL="${PROD_URL%/}"
DEV_HOST="${DEV_URL#*://}"; PROD_HOST="${PROD_URL#*://}"
[[ "${DEV_HOST}" != "${PROD_HOST}" ]] || die "DEV_URL and PROD_URL are the same host (${DEV_HOST}); refusing."

say "== Preflight"
for h in "${DEV_SSH}" "${PROD_SSH}"; do
  ssh "${SSH_OPTS[@]}" "${h}" true 2>/dev/null || die "cannot SSH to ${h} (check the alias, key and keychain passphrase)"
  say "  ${h}: reachable"
done
dev_wp core is-installed  >/dev/null 2>&1 || die "WordPress not found on dev at ${DEV_PATH}"
prod_wp core is-installed >/dev/null 2>&1 || die "WordPress not found on prod at ${PROD_PATH}"

DEV_PREFIX="$(dev_wp db prefix | tr -d '
')"
PROD_PREFIX="$(prod_wp db prefix | tr -d '
')"
[[ "${DEV_PREFIX}" =~ ^[A-Za-z0-9_]+$ ]]  || die "unexpected dev table prefix: '${DEV_PREFIX}'"
[[ "${PROD_PREFIX}" =~ ^[A-Za-z0-9_]+$ ]] || die "unexpected prod table prefix: '${PROD_PREFIX}'"
say "  dev:  WordPress at ${DEV_PATH}, table prefix '${DEV_PREFIX}'"
say "  prod: WordPress at ${PROD_PATH}, table prefix '${PROD_PREFIX}'"
if [[ "${DEV_PREFIX}" != "${PROD_PREFIX}" ]]; then
  say "  prefixes differ: table names in the dump are renamed ${DEV_PREFIX}* -> ${PROD_PREFIX}*"
  # If one prefix starts with the other, the "starts with dev prefix" option scan
  # could catch prod-named options. Refuse rather than guess.
  case "${PROD_PREFIX}" in "${DEV_PREFIX}"*) die "prod prefix starts with dev prefix; option handling would be ambiguous" ;; esac
  case "${DEV_PREFIX}" in "${PROD_PREFIX}"*) die "dev prefix starts with prod prefix; option handling would be ambiguous" ;; esac
fi

# Prod must already answer at PROD_URL, otherwise the kept siteurl/home would be wrong.
prod_siteurl="$(prod_wp option get siteurl | tr -d '
')"
prod_home="$(prod_wp option get home | tr -d '
')"
say "  prod siteurl: ${prod_siteurl}   home: ${prod_home}   (target ${PROD_URL})"
if [[ "${prod_siteurl%/}" != "${PROD_URL}" || "${prod_home%/}" != "${PROD_URL}" ]]; then
  die "prod's siteurl/home do not match PROD_URL=${PROD_URL}. Fix prod's address (or PROD_URL) first; the push keeps prod's own siteurl/home."
fi

plugins_dev="$(dev_wp option get active_plugins --format=json 2>/dev/null || echo '?')"
plugins_prod="$(prod_wp option get active_plugins --format=json 2>/dev/null || echo '?')"
if [[ "${plugins_dev}" != "${plugins_prod}" ]]; then
  say "  WARNING: active_plugins differ. The push copies dev's list to prod, but NOT plugin files."
  say "    dev:  ${plugins_dev}"
  say "    prod: ${plugins_prod}"
fi
theme_dev="$(dev_wp option get stylesheet 2>/dev/null | tr -d '[:space:]' || true)"
theme_prod="$(prod_wp option get stylesheet 2>/dev/null | tr -d '[:space:]' || true)"
if [[ "${theme_dev}" != "${theme_prod}" ]]; then
  say "  WARNING: active theme differs (dev '${theme_dev}', prod '${theme_prod}'). The push copies dev's choice; release the theme to prod first if needed."
fi

php_files="$(dev_ssh "cd \"${DEV_RPATH}/wp-content/uploads\" && find . -type f \\( -iname '*.php' -o -iname '*.php?' -o -iname '*.phtml' -o -iname '*.phar' -o -iname '*.pht' \\) -print" || true)"
if [[ -n "${php_files}" ]]; then
  say "  WARNING: PHP-like files found in dev uploads (they will NOT be copied; check them):"
  printf '%s\n' "${php_files}" | sed 's/^/    /'
fi

# Prefix-named options. WordPress stores roles as option "<prefix>user_roles".
# Prod must keep its own; dev's must not be left behind under dev's prefix.
STEP="checking prefix-named options"
dev_popts="$(printf "SELECT option_name FROM %soptions WHERE LEFT(option_name, %d) = '%s' ORDER BY option_name;\n" "${DEV_PREFIX}" "${#DEV_PREFIX}" "${DEV_PREFIX}" | sql_on dev | tr -d '\r')"
prod_popts="$(printf "SELECT option_name FROM %soptions WHERE LEFT(option_name, %d) = '%s' ORDER BY option_name;\n" "${PROD_PREFIX}" "${#PROD_PREFIX}" "${PROD_PREFIX}" | sql_on prod | tr -d '\r')"
say "  dev prefix-named options:  $(echo ${dev_popts})"
say "  prod prefix-named options: $(echo ${prod_popts})"
grep -qx "${PROD_PREFIX}user_roles" <<<"${prod_popts}" || die "prod has no ${PROD_PREFIX}user_roles option; refusing to push."

# Authors: every post_author must exist as a user ID on prod.
author_check() {  # ${1} = dev|prod: which posts table to read
  local ids prod_ids missing="" id pfx
  if [[ "${1}" == dev ]]; then pfx="${DEV_PREFIX}"; else pfx="${PROD_PREFIX}"; fi
  ids="$(printf "SELECT DISTINCT post_author FROM %sposts WHERE post_author <> 0;\n" "${pfx}" | sql_on "${1}" | tr -d '\r')"
  prod_ids="$(printf "SELECT ID FROM %susers;\n" "${PROD_PREFIX}" | sql_on prod | tr -d '\r')"
  for id in ${ids}; do
    [[ "${id}" =~ ^[0-9]+$ ]] || continue
    grep -qx "${id}" <<<"${prod_ids}" || missing="${missing} ${id}"
  done
  printf '%s' "${missing# }"
}
author_fix_hint() {
  say "  Create a user on prod with that ID, or reassign those posts to prod's '${AUTHOR_LOGIN}' user:"
  say "    ssh ${PROD_SSH} 'cd \"${PROD_RPATH}\" && wp db query \"UPDATE ${PROD_PREFIX}posts SET post_author = (SELECT ID FROM ${PROD_PREFIX}users WHERE user_login = '\\''${AUTHOR_LOGIN}'\\'') WHERE post_author IN (${1})\"'"
}
STEP="author check"
missing="$(author_check dev)"
if [[ -n "${missing}" ]]; then
  say "  WARNING: dev posts use author ID(s) that do not exist on prod: ${missing}"
  author_fix_hint "${missing// /,}"
  say "  The push will continue; after the import it stops with the fix command above."
else
  say "  authors: every dev post author exists on prod"
fi

# Prod admin access before the push (baseline).
admin_ok() {
  local admins caps
  admins="$(prod_wp user list --role=administrator --field=ID 2>/dev/null | tr -d '\r' || true)"
  caps="$(prod_wp cap list administrator 2>/dev/null | tr -d '\r' || true)"
  [[ -n "${admins}" ]] && grep -qx 'manage_options' <<<"${caps}"
}
STEP="admin access check"
admin_ok || die "prod has no administrator with manage_options before the push; fix prod first."
say "  prod administrators: OK (manage_options present)"

# ---------------------------------------------------------------- summary
STEP="summary"
mkdir -p "${STATE_DIR}"
say ""
say "== What will go live on ${PROD_URL}"
if [[ -s "${LAST_PUSH_FILE}" ]]; then
  since="$(head -n1 "${LAST_PUSH_FILE}" | tr -d '\r')"
  [[ "${since}" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}\ [0-9]{2}:[0-9]{2}:[0-9]{2}$ ]] || die "${LAST_PUSH_FILE} is not a UTC timestamp 'YYYY-MM-DD HH:MM:SS'"
  say "Content on dev modified since the last successful push (${since} UTC):"
  where="AND post_modified_gmt > '${since}'"
else
  say "No previous push recorded: this is the first push. All content on dev:"
  where=""
fi
rows="$(printf "SELECT post_type, post_status, DATE_FORMAT(post_modified, '%%Y-%%m-%%d %%H:%%i'), REPLACE(REPLACE(post_title, '\\\\t', ' '), '\\\\n', ' ') FROM %sposts WHERE post_type IN (%s) AND post_status NOT IN ('auto-draft', 'inherit') %s ORDER BY post_modified_gmt DESC;\n" "${DEV_PREFIX}" "${CONTENT_TYPES}" "${where}" | sql_on dev | tr -d '\r')"
if [[ -z "${rows}" ]]; then
  say "  (no content items changed; settings, menus or media may still have changed)"
else
  printf '%s\n' "${rows}" | awk -F'\t' 'BEGIN{printf "  %-10s %-9s %-17s %s\n", "TYPE", "STATUS", "MODIFIED", "TITLE"} {printf "  %-10s %-9s %-17s %s\n", $1, $2, $3, $4}'
  say "  ($(printf '%s\n' "${rows}" | wc -l | tr -d ' ') item(s))"
fi
say "Note: the push replaces prod's content tables with dev's, so items deleted on dev also disappear from prod."
say "Times are dev's site time."

if (( DRY_RUN )); then
  say ""
  say "Dry run: stopping here. Nothing was changed."
  exit 0
fi

say ""
read -r -p "Type 'push' to copy dev to prod: " confirm || confirm=""
[[ "${confirm}" == "push" ]] || die "Cancelled. Nothing was changed."
if (( PRUNE )); then
  read -r -p "--prune will DELETE prod upload files missing on dev. Type 'prune' to allow: " confirm || confirm=""
  [[ "${confirm}" == "prune" ]] || die "Cancelled. Nothing was changed."
fi

# Time captured BEFORE the export, so edits made during the push show up next time.
push_started="$(date -u '+%Y-%m-%d %H:%M:%S')"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/gz-promote.XXXXXX")"

# ---------------------------------------------------------------- backup
STEP="backing up prod database"
say ""
say "== Backup"
stamp="$(prod_ssh 'date +%Y%m%d-%H%M%S' | tr -d '
')"
[[ "${stamp}" =~ ^[0-9]{8}-[0-9]{6}$ ]] || die "could not get a timestamp from prod"
BACKUP_FILE="${BACKUP_DIR}/prod-${stamp}.sql.gz"
prod_ssh "mkdir -p ${BACKUP_DIR} && chmod 700 ${BACKUP_DIR} && cd \"${PROD_RPATH}\" && wp db export - --quiet | gzip -c > ${BACKUP_FILE} && gzip -t ${BACKUP_FILE} && chmod 600 ${BACKUP_FILE}"
prod_ssh "ls -1 ${BACKUP_DIR}/prod-*.sql.gz | sort | awk -v k=${KEEP_BACKUPS} '{a[NR]=\$0} END {for (i = 1; i <= NR - k; i++) print a[i]}' | while read -r f; do rm -f -- \"\${f}\"; done; ls -1 ${BACKUP_DIR}/prod-*.sql.gz | wc -l" | sed 's/^/  backups kept on prod: /'
say "  saved ${BACKUP_FILE} on prod"
ROLLBACK="ssh ${PROD_SSH} 'cd \"${PROD_RPATH}\" && gunzip -c ${BACKUP_FILE} | wp db import - && wp cache flush && wp rewrite flush'"
say "  rollback: ${ROLLBACK}"

# ---------------------------------------------------------------- save prod options
STEP="saving prod options"
: > "${WORK}/keep.list"
keep_all="${KEEP_OPTIONS}"
for o in ${prod_popts}; do keep_all="${keep_all} ${o}"; done
for opt in ${keep_all}; do
  [[ "${opt}" =~ ^[A-Za-z0-9_.:-]+$ ]] || die "unexpected option name: ${opt}"
  if prod_wp option get "${opt}" --format=json > "${WORK}/opt.${opt}.json" 2>/dev/null; then
    echo "${opt}" >> "${WORK}/keep.list"
  else
    rm -f "${WORK}/opt.${opt}.json"
  fi
done
grep -qx "${PROD_PREFIX}user_roles" "${WORK}/keep.list" || die "could not save prod's ${PROD_PREFIX}user_roles; nothing imported yet."
say "  prod options kept: $(tr '\n' ' ' < "${WORK}/keep.list")"

# ---------------------------------------------------------------- export / import
STEP="copying content tables dev -> prod"
say ""
say "== Content tables"
tables=""
for t in posts postmeta terms term_taxonomy term_relationships termmeta options; do
  tables="${tables},${DEV_PREFIX}${t}"
done
tables="${tables#,}"

# Rename table names only where a statement names a table: at the start of a line,
# optionally after a /*!NNNNN comment, backtick-quoted. mysqldump escapes newlines
# inside values, so post content never starts a line.
rename_prefix() {
  if [[ "${DEV_PREFIX}" == "${PROD_PREFIX}" ]]; then cat; return; fi
  sed -E "s/^(\/\*![0-9]+ )?(DROP TABLE IF EXISTS|CREATE TABLE IF NOT EXISTS|CREATE TABLE|INSERT INTO|LOCK TABLES|ALTER TABLE) \`${DEV_PREFIX}/\1\2 \`${PROD_PREFIX}/"
}

CHANGED=1
set +e
dev_ssh "cd \"${DEV_RPATH}\" && wp db export - --tables=${tables} --quiet | gzip -c" \
  | gunzip -c | rename_prefix | gzip -c \
  | prod_ssh "cd \"${PROD_RPATH}\" && gunzip -c | wp db import -"
rc=("${PIPESTATUS[@]}")
set -e
for s in "${rc[@]}"; do (( s == 0 )) || { echo "pipeline exit codes: ${rc[*]}" >&2; false; }; done
say "  imported: ${tables} (renamed to prefix '${PROD_PREFIX}')"

# ---------------------------------------------------------------- restore kept options
STEP="restoring prod options"
while read -r opt; do
  [[ -n "${opt}" ]] || continue
  prod_wp option update "${opt}" --format=json < "${WORK}/opt.${opt}.json" >/dev/null
done < "${WORK}/keep.list"
say "  restored prod options"

# Remove imported dev prefix-named options (e.g. <devprefix>user_roles).
if [[ "${DEV_PREFIX}" != "${PROD_PREFIX}" ]]; then
  STEP="removing dev prefix-named options"
  imported="$(printf "SELECT option_name FROM %soptions WHERE LEFT(option_name, %d) = '%s' ORDER BY option_name;\n" "${PROD_PREFIX}" "${#DEV_PREFIX}" "${DEV_PREFIX}" | sql_on prod | tr -d '\r')"
  for o in ${imported}; do
    [[ "${o}" =~ ^[A-Za-z0-9_.:-]+$ ]] || die "unexpected option name: ${o}"
    suffix="${o#"${DEV_PREFIX}"}"
    if ! grep -qx "${PROD_PREFIX}${suffix}" <<<"${prod_popts}"; then
      say "  NOTE: dev had option ${o} but prod had no ${PROD_PREFIX}${suffix}; dropping dev's copy."
    fi
    prod_wp option delete "${o}" >/dev/null
    say "  deleted imported option ${o}"
  done
fi
prod_wp transient delete --all >/dev/null || true
say "  transients deleted"

# ---------------------------------------------------------------- admin access check
STEP="admin access check after import"
if ! admin_ok; then
  say ""
  say "ERROR: after the import, prod has no administrator with manage_options. Restoring the backup..."
  if restore_backup; then
    say "Backup ${BACKUP_FILE} restored. Prod is as it was before the push."
  else
    say "AUTOMATIC RESTORE FAILED. Restore by hand: ${ROLLBACK}"
  fi
  say "The last-push time was NOT updated."
  CHANGED=0
  exit 1
fi
say "  prod administrators still OK (manage_options present)"

# ---------------------------------------------------------------- search-replace
STEP="search-replace on prod"
say ""
say "== URL rewrite on prod"
skip="--skip-tables=${PROD_PREFIX}users,${PROD_PREFIX}usermeta"
# '//host' covers https://, http:// and protocol-relative URLs; the second form
# covers JSON-escaped URLs (https:\/\/host) in block attributes.
prod_wp search-replace "'//${DEV_HOST}'" "'//${PROD_HOST}'" --all-tables-with-prefix "${skip}" --report-changed-only | sed 's/^/  /'
prod_wp search-replace "'\\/\\/${DEV_HOST}'" "'\\/\\/${PROD_HOST}'" --all-tables-with-prefix "${skip}" --report-changed-only | sed 's/^/  /'

# ---------------------------------------------------------------- authors after import
STEP="author check after import"
missing="$(author_check prod)"
author_problem=0
if [[ -n "${missing}" ]]; then
  author_problem=1
  say ""
  say "WARNING: prod posts now use author ID(s) missing from prod's users: ${missing}"
  author_fix_hint "${missing// /,}"
fi

# ---------------------------------------------------------------- uploads
STEP="copying uploads"
say ""
say "== Uploads"
mkdir -p "${CACHE_DIR}"
excludes=()
for e in ${EXEC_EXTS}; do
  excludes+=("--exclude=*.${e}")
  excludes+=("--exclude=*.$(printf '%s' "${e}" | tr 'a-z' 'A-Z')")
done
excludes+=(--exclude='.htaccess' --exclude='.user.ini' --exclude='.DS_Store')
RSH="ssh ${SSH_OPTS[*]}"
DEV_UP="${DEV_SSH}:$(rsync_path "${DEV_PATH}")/wp-content/uploads/"
PROD_UP="${PROD_SSH}:$(rsync_path "${PROD_PATH}")/wp-content/uploads/"
# The local cache mirrors dev (deleting inside the cache is harmless).
rsync -rt --delete "${excludes[@]}" -e "${RSH}" "${DEV_UP}" "${CACHE_DIR}/"
if (( PRUNE )); then
  rsync -rt --delete "${excludes[@]}" -e "${RSH}" "${CACHE_DIR}/" "${PROD_UP}"
  say "  copied uploads to prod, and removed prod files missing on dev (--prune)"
else
  rsync -rt "${excludes[@]}" -e "${RSH}" "${CACHE_DIR}/" "${PROD_UP}"
  say "  copied new/changed uploads to prod (additive; nothing deleted)"
fi

# ---------------------------------------------------------------- flush
STEP="flushing caches"
prod_wp cache flush >/dev/null
prod_wp rewrite flush >/dev/null

# ---------------------------------------------------------------- done
STEP="finishing"
if (( author_problem )); then
  say ""
  say "Finished WITH A WARNING: fix the author IDs above. The last-push time was NOT updated."
  say "Database rollback if needed: ${ROLLBACK}"
  exit 1
fi
printf '%s\n' "${push_started}" > "${LAST_PUSH_FILE}"
CHANGED=0
say ""
say "== Done"
say "  dev content is live on ${PROD_URL}"
say "  last-push time recorded: ${push_started} UTC"
say "  database backup: ${BACKUP_FILE} on prod"
say "  rollback: ${ROLLBACK}"
say "  Check ${PROD_URL} in a browser."

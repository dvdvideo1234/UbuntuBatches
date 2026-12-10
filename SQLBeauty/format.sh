#!/bin/bash
#
# format.sh - Beautify PL/SQL source files with Oracle SQLcl (RHEL 8 / Ubuntu)
#
# Self-contained: downloads SQLcl into <dir>/sqlcl on first run, where <dir>
# is the -d folder (or <script folder>/temp when -d is not given)
# (wget, falls back to curl) and starts it directly with SQLCL_JAVA.
# It does not read or change JAVA_HOME, PATH, profiles, or any other
# tool on the system. All its own temp files live in that sqlcl folder.
# Distro information: cat /etc/os-release
# Install java: sudo apt install openjdk-17-jdk
#
# Usage:
#   format.sh [-d dir] [-r rules.xml] [-m buffer|file] [-n] [-u] <file|dir> [...]
#   format.sh [-d dir] -t [-a my.arbori] [-r rules.xml] [-n] [-u] <file|dir> [...]
#   format.sh -c commented.xml > clean.xml
#   format.sh -t -r rules.xml -n /path/to/folder   # your XML + Trivadis Arbori, dry run
#   format.sh -t -r rules.xml /path/to/folder      # same, for real
#   format.sh -t /path/to/folder                     # Trivadis' own complete style
#   format.sh -a my.arbori -r rules.xml src        # your own Arbori program
#   format.sh -t -u ...                              # download the Trivadis files again (update)
#   format.sh -d /tmp/fmt -t src                     # keep downloads and temp files in /tmp/fmt
#
#   -d dir         folder for downloads and temp files (created if missing;
#                  default: <script folder>/temp)
#   -r rules.xml   SQL Developer formatter export (custom style)
#   -m method      buffer (default): GET + FORMAT BUFFER + SAVE
#                  file: FORMAT FILE (same result)
#   -n             dry run: write <file>.fmt next to each file, don't replace
#   -t             use the Trivadis formatter (tvdformat.jar + Arbori program)
#                  instead of SQLcl FORMAT; downloaded automatically from GitHub.
#                  Without -r it uses Trivadis' own XML settings.
#   -a file.arbori own Arbori program for -t (default: Trivadis Arbori); implies -t
#   -u             force re-download (SQLcl, or the Trivadis files with -t)
#   -c rules.xml   print a clean copy of a rules file (no <?xml?> header,
#                  comments, indentation or blank lines) and exit
#   -h             help
#
# Rules files may contain comments: they are cleaned automatically before use.
#
# Directories are searched recursively for:
#   *.pks *.pkb *.pck *.sql *.prc *.fnc *.trg *.typ *.tps *.tpb
# The original of every changed file is kept as <file>.bak

set -u

# ---------------------------------------------------------------- settings (hardcoded)
SQLCL_JAVA_CANDIDATES=(
  /usr/lib/jvm/jre-17/bin/java                  # RHEL 8
  /usr/lib/jvm/jre-21/bin/java                  # RHEL 8
  /usr/lib/jvm/jre-25/bin/java                  # RHEL 8
  /usr/lib/jvm/jre-17-openjdk/bin/java          # RHEL 8
  /usr/lib/jvm/jre-17-openjdk/bin/java          # RHEL 8
  /usr/lib/jvm/jre-17-openjdk/bin/java          # RHEL 8
  /usr/lib/jvm/jre-17-openjdk-amd64/bin/java    # RHEL 8
  /usr/lib/jvm/jre-21-openjdk-amd64/bin/java    # RHEL 8
  /usr/lib/jvm/jre-25-openjdk-amd64/bin/java    # RHEL 8
  /usr/lib/jvm/java-17/bin/java                 # Ubuntu
  /usr/lib/jvm/java-21/bin/java                 # Ubuntu
  /usr/lib/jvm/java-25/bin/java                 # Ubuntu
  /usr/lib/jvm/java-17-openjdk/bin/java         # Ubuntu
  /usr/lib/jvm/java-21-openjdk/bin/java         # Ubuntu
  /usr/lib/jvm/java-25-openjdk/bin/java         # Ubuntu
  /usr/lib/jvm/java-17-openjdk-amd64/bin/java   # Ubuntu
  /usr/lib/jvm/java-21-openjdk-amd64/bin/java   # Ubuntu
  /usr/lib/jvm/java-25-openjdk-amd64/bin/java   # Ubuntu
  /usr/lib/jvm/default-java/bin/java            # Ubuntu, any version
)

SQLCL_GHU=https://raw.githubusercontent.com/Trivadis/plsql-formatter-settings/main/settings/sql_developer
SQLCL_TVD_JAR_URL=https://github.com/Trivadis/plsql-formatter-settings/releases/latest/download/tvdformat.jar
SQLCL_URL=https://download.oracle.com/otn_software/java/sqldeveloper/sqlcl-latest.zip
SQLCL_EXTENSIONS="pks pkb pck sql prc fnc trg typ tps tpb"
SQLCL_MAIN_DEFAULT=oracle.dbtools.raptor.scriptrunner.cmdline.SqlCli

SQLCL_DIR_TARG=""
SQLCL_SCR_NAME=$(readlink -f "$0")
SQLCL_SCR_PATH=$(dirname "$SQLCL_SCR_NAME")

SQLCL_RULES=""
SQLCL_CLEAN_ONLY=""
SQLCL_METHOD=buffer
SQLCL_TRIVADIS=0
SQLCL_ARBORI=""
SQLCL_DRY_RUN=0
SQLCL_FORCE_DOWNLOAD=0

# Console output: every message goes through sqlcl_info
#   sqlcl_info "text"  -> prints ">> text"
#   sqlcl_info         -> prints an empty line
sqlcl_info() {
  if [ $# -eq 0 ]; then echo; else echo ">> $*"; fi
}
sqlcl_die() { sqlcl_info "ERROR: $*" >&2; exit 1; }

# File output: every line written to a file goes through sqlcl_write
#   sqlcl_write <file> "text"  -> appends "text" as one line to <file>
sqlcl_write() {
  echo "${*:2}" >> "$1"
}
# Clean a formatter rules file (SQLcl silently ignores files with
# an <?xml?> header or comments). $1 = input file, output to stdout.
sqlcl_clean_rules() {
  tr -d '\r' < "$1" \
    | perl -0pe 's/<\?xml.*?\?>//s; s/<!--.*?-->//sg; s/^[ \t]+//mg; s/^\s*\n//mg'
}

sqlcl_usage() { sed -n '3,39p' "$0" | sed 's/^# \{0,1\}//'; exit "${1:-0}"; }

# ---------------------------------------------------------------- options
while getopts ":d:r:m:c:a:tnuh" SQLCL_OPT; do
  case $SQLCL_OPT in
    d) SQLCL_DIR_TARG=$OPTARG ;;
    r) SQLCL_RULES=$OPTARG ;;
    m) SQLCL_METHOD=$OPTARG ;;
    c) SQLCL_CLEAN_ONLY=$OPTARG ;;
    t) SQLCL_TRIVADIS=1 ;;
    a) SQLCL_ARBORI=$OPTARG; SQLCL_TRIVADIS=1 ;;
    n) SQLCL_DRY_RUN=1 ;;
    u) SQLCL_FORCE_DOWNLOAD=1 ;;
    h) sqlcl_usage 0 ;;
    :) sqlcl_die "option -$OPTARG needs an argument" ;;
    *) sqlcl_usage 1 ;;
  esac
done
shift $((OPTIND - 1))

# -c: only clean a rules file, nothing else (no Java, no download)
if [ -n "$SQLCL_CLEAN_ONLY" ]; then
  [ -r "$SQLCL_CLEAN_ONLY" ] || sqlcl_die "rules file not readable: $SQLCL_CLEAN_ONLY"
  command -v perl >/dev/null 2>&1 || sqlcl_die "perl is missing"
  sqlcl_clean_rules "$SQLCL_CLEAN_ONLY"
  exit $?
fi

[ $# -ge 1 ] || sqlcl_usage 1
case $SQLCL_METHOD in
  buffer|file) ;;
  *) sqlcl_die "-m must be buffer or file" ;;
esac

# ---------------------------------------------------------------- checks
[ -n "$SQLCL_DIR_TARG" ] || SQLCL_DIR_TARG="${SQLCL_SCR_PATH}/temp"
mkdir -p "$SQLCL_DIR_TARG" || sqlcl_die "cannot create $SQLCL_DIR_TARG"
SQLCL_DIR_TARG=$(readlink -f "$SQLCL_DIR_TARG")

SQLCL_BASE=$SQLCL_DIR_TARG/sqlcl
mkdir -p "$SQLCL_BASE" || sqlcl_die "cannot create $SQLCL_BASE"
SQLCL_HOME=$SQLCL_BASE/sqlcl

sqlcl_java_major() {   # prints the major version of the java binary in $1
  "$1" -version 2>&1 | awk -F'"' '/version/ {split($2,v,"."); print v[1]; exit}'
}

# Last resort: any Java under /usr/lib/jvm (checked after the preferred list)
SQLCL_JAVA_CANDIDATES+=( /usr/lib/jvm/*/bin/java )

SQLCL_JAVA=""
for SQLCL_CAND in "${SQLCL_JAVA_CANDIDATES[@]}"; do
  [ -x "$SQLCL_CAND" ] || continue
  SQLCL_JAVA_MAJOR=$(sqlcl_java_major "$SQLCL_CAND")
  if [ "${SQLCL_JAVA_MAJOR:-0}" -ge 17 ] 2>/dev/null; then
    SQLCL_JAVA=$SQLCL_CAND
    break
  fi
done
[ -n "$SQLCL_JAVA" ] || sqlcl_die "no Java 17 or newer found in /usr/lib/jvm"

command -v unzip >/dev/null 2>&1 || sqlcl_die "unzip is missing: sudo dnf install -y unzip (RHEL) / sudo apt install unzip (Ubuntu)"

if [ -n "$SQLCL_RULES" ]; then
  [ -r "$SQLCL_RULES" ] || sqlcl_die "rules file not readable: $SQLCL_RULES"
  SQLCL_RULES=$(readlink -f "$SQLCL_RULES")
fi
if [ -n "$SQLCL_ARBORI" ]; then
  [ -r "$SQLCL_ARBORI" ] || sqlcl_die "Arbori file not readable: $SQLCL_ARBORI"
  SQLCL_ARBORI=$(readlink -f "$SQLCL_ARBORI")
fi
command -v perl >/dev/null 2>&1 || sqlcl_die "perl is missing"

# An Arbori path in the XML (<formatProgramURL>) works like -a (and turns on -t)
if [ -z "$SQLCL_ARBORI" ] && [ -n "$SQLCL_RULES" ]; then
  SQLCL_XML_ARBORI=$(sqlcl_clean_rules "$SQLCL_RULES" \
    | sed -n 's:.*<formatProgramURL>[[:space:]]*\(.*[^[:space:]]\)[[:space:]]*</formatProgramURL>.*:\1:p' | head -1)
  if [ -n "$SQLCL_XML_ARBORI" ] && [ "$SQLCL_XML_ARBORI" != default ]; then
    SQLCL_TRIVADIS=1
    case $SQLCL_XML_ARBORI in
      /*) SQLCL_ARBORI_TRY=("$SQLCL_XML_ARBORI") ;;
      *)  SQLCL_ARBORI_TRY=(
            "$(dirname "$SQLCL_RULES")/$SQLCL_XML_ARBORI"   # next to the XML
            "$SQLCL_SCR_PATH/$SQLCL_XML_ARBORI"             # script folder
            "$PWD/$SQLCL_XML_ARBORI"                        # current folder
            "$SQLCL_BASE/$SQLCL_XML_ARBORI"                 # sqlcl temp folder
          ) ;;
    esac
    for SQLCL_CAND in "${SQLCL_ARBORI_TRY[@]}"; do
      if [ -r "$SQLCL_CAND" ]; then SQLCL_ARBORI=$(readlink -f "$SQLCL_CAND"); break; fi
    done
    # The Trivadis Arbori file is downloaded later; an empty value means "use it"
    if [ -z "$SQLCL_ARBORI" ] && [ "$(basename "$SQLCL_XML_ARBORI")" != trivadis_custom_format.arbori ]; then
      sqlcl_die "Arbori file from <formatProgramURL> not found: $SQLCL_XML_ARBORI (tried: ${SQLCL_ARBORI_TRY[*]})"
    fi
  fi
fi

# ---------------------------------------------------------------- download
sqlcl_download() {   # $1 = url, $2 = target file
  if command -v wget >/dev/null 2>&1; then
    sqlcl_info "Downloading with wget: $1"
    wget -q --show-progress -O "$2" "$1"
  elif command -v curl >/dev/null 2>&1; then
    sqlcl_info "Downloading with curl: $1"
    curl -fL --progress-bar -o "$2" "$1"
  else
    sqlcl_die "neither wget nor curl is installed"
  fi
}

if [ "$SQLCL_TRIVADIS" -eq 1 ]; then
  # ---------------------------------------------------------------- Trivadis formatter files
  SQLCL_TVD_DIR=$SQLCL_BASE/trivadis
  mkdir -p "$SQLCL_TVD_DIR" || sqlcl_die "cannot create $SQLCL_TVD_DIR"
  SQLCL_TVD_JAR=$SQLCL_TVD_DIR/tvdformat.jar

  if [ ! -s "$SQLCL_TVD_JAR" ] || [ "$SQLCL_FORCE_DOWNLOAD" -eq 1 ]; then
    sqlcl_download "$SQLCL_TVD_JAR_URL" "$SQLCL_TVD_JAR.part" || { rm -f "$SQLCL_TVD_JAR.part"; sqlcl_die "download failed: tvdformat.jar"; }
    unzip -tq "$SQLCL_TVD_JAR.part" >/dev/null 2>&1 || { rm -f "$SQLCL_TVD_JAR.part"; sqlcl_die "tvdformat.jar is not valid (proxy/login page?)"; }
    mv -f "$SQLCL_TVD_JAR.part" "$SQLCL_TVD_JAR"
  fi

  for SQLCL_TVD_FILE in trivadis_advanced_format.xml trivadis_custom_format.arbori; do
    if [ ! -s "$SQLCL_TVD_DIR/$SQLCL_TVD_FILE" ] || [ "$SQLCL_FORCE_DOWNLOAD" -eq 1 ]; then
      sqlcl_download "$SQLCL_GHU/$SQLCL_TVD_FILE" "$SQLCL_TVD_DIR/$SQLCL_TVD_FILE.part" \
        || { rm -f "$SQLCL_TVD_DIR/$SQLCL_TVD_FILE.part"; sqlcl_die "download failed: $SQLCL_TVD_FILE"; }
      # an HTML error page instead of the real file starts with "<!" or "<html"
      if head -c 200 "$SQLCL_TVD_DIR/$SQLCL_TVD_FILE.part" | grep -qi '<!doctype\|<html'; then
        rm -f "$SQLCL_TVD_DIR/$SQLCL_TVD_FILE.part"; sqlcl_die "$SQLCL_TVD_FILE: got a web page, not the file (proxy?)"
      fi
      mv -f "$SQLCL_TVD_DIR/$SQLCL_TVD_FILE.part" "$SQLCL_TVD_DIR/$SQLCL_TVD_FILE"
    fi
  done

  [ -n "$SQLCL_RULES" ]  || SQLCL_RULES=$SQLCL_TVD_DIR/trivadis_advanced_format.xml
  [ -n "$SQLCL_ARBORI" ] || SQLCL_ARBORI=$SQLCL_TVD_DIR/trivadis_custom_format.arbori
else
  if [ ! -d "$SQLCL_HOME/lib" ] || [ "$SQLCL_FORCE_DOWNLOAD" -eq 1 ]; then
    mkdir -p "$SQLCL_BASE" || sqlcl_die "cannot create $SQLCL_BASE"
    SQLCL_ZIP=$SQLCL_BASE/sqlcl-latest.zip.part

    sqlcl_download "$SQLCL_URL" "$SQLCL_ZIP" || { rm -f "$SQLCL_ZIP"; sqlcl_die "download failed"; }
    unzip -tq "$SQLCL_ZIP" >/dev/null 2>&1 || { rm -f "$SQLCL_ZIP"; sqlcl_die "downloaded file is not a valid zip (proxy/login page?)"; }

    rm -rf "$SQLCL_HOME"
    unzip -q "$SQLCL_ZIP" -d "$SQLCL_BASE" || sqlcl_die "unzip failed"
    rm -f "$SQLCL_ZIP" "$SQLCL_BASE/.selftest_ok"
    sqlcl_info "SQLcl installed in $SQLCL_HOME"
  fi

  # ---------------------------------------------------------------- how to start SQLcl without its launcher
  # Take the main class from SQLcl's own launcher script if present, else the known default.
  SQLCL_MAIN=$(grep -ho 'oracle\.dbtools[A-Za-z0-9_.]*SqlCli' "$SQLCL_HOME/bin/sql" 2>/dev/null | head -1)
  SQLCL_MAIN=${SQLCL_MAIN:-$SQLCL_MAIN_DEFAULT}
  SQLCL_CP="$SQLCL_HOME/lib/*:$SQLCL_HOME/lib/ext/*"

  sqlcl_run() {   # runs SQLcl with SQLCL_JAVA; arguments are passed to SQLcl
    if [ -n "$SQLCL_RULES" ]; then
      SQLFORMATPATH=$SQLCL_RULES "$SQLCL_JAVA" -Xss10M -Djava.awt.headless=true \
        -cp "$SQLCL_CP" "$SQLCL_MAIN" "$@"
    else
      "$SQLCL_JAVA" -Xss10M -Djava.awt.headless=true \
        -cp "$SQLCL_CP" "$SQLCL_MAIN" "$@"
    fi
  }

  # Self-test once per installation
  if [ ! -f "$SQLCL_BASE/.selftest_ok" ]; then
    sqlcl_run -V >/dev/null 2>&1 || sqlcl_die "SQLcl failed to start with $SQLCL_JAVA (main class: $SQLCL_MAIN). Try -u to re-download."
    touch "$SQLCL_BASE/.selftest_ok"
  fi
fi

# ---------------------------------------------------------------- collect files
SQLCL_FILE_LIST=$SQLCL_BASE/files.$$.lst
SQLCL_CMD_FILE=$SQLCL_BASE/format.$$.sql
: > "$SQLCL_FILE_LIST" || sqlcl_die "cannot write in $SQLCL_BASE"
: > "$SQLCL_CMD_FILE"
trap 'rm -f "$SQLCL_FILE_LIST" "$SQLCL_CMD_FILE"' EXIT

SQLCL_FIND_ARGS=()
for SQLCL_EXT in $SQLCL_EXTENSIONS; do
  [ ${#SQLCL_FIND_ARGS[@]} -gt 0 ] && SQLCL_FIND_ARGS+=(-o)
  SQLCL_FIND_ARGS+=(-iname "*.$SQLCL_EXT")
done

for SQLCL_TARGET in "$@"; do
  if [ -d "$SQLCL_TARGET" ]; then
    find "$SQLCL_TARGET" -type f \( "${SQLCL_FIND_ARGS[@]}" \) -print >> "$SQLCL_FILE_LIST"
  elif [ -f "$SQLCL_TARGET" ]; then
    sqlcl_write "$SQLCL_FILE_LIST" "$SQLCL_TARGET"
  else
    sqlcl_info "WARNING: skipping, not found: $SQLCL_TARGET"
  fi
done

[ -s "$SQLCL_FILE_LIST" ] || sqlcl_die "no files to format"

# ---------------------------------------------------------------- build SQLcl command file
# Work folder: every source is copied to <n>.sql (no spaces, no quotes needed)
SQLCL_WORK=$SQLCL_BASE/work.$$
rm -rf "$SQLCL_WORK"; mkdir -p "$SQLCL_WORK" || sqlcl_die "cannot create $SQLCL_WORK"
trap 'rm -rf "$SQLCL_FILE_LIST" "$SQLCL_CMD_FILE" "$SQLCL_WORK"' EXIT

sqlcl_write "$SQLCL_CMD_FILE" "set termout off"
if [ -n "$SQLCL_RULES" ]; then
  SQLCL_RULES_COPY=$SQLCL_BASE/format_rules.xml
  sqlcl_clean_rules "$SQLCL_RULES" > "$SQLCL_RULES_COPY" || sqlcl_die "cannot copy rules file"
  sqlcl_write "$SQLCL_CMD_FILE" "format rules $SQLCL_RULES_COPY"
fi

SQLCL_N=0
while IFS= read -r SQLCL_F; do
  SQLCL_N=$((SQLCL_N + 1))
  SQLCL_ABS=$(readlink -f "$SQLCL_F")
  rm -f "$SQLCL_ABS.fmt"
  cp "$SQLCL_ABS" "$SQLCL_WORK/$SQLCL_N.sql" || sqlcl_die "cannot copy $SQLCL_F"
  if [ "$SQLCL_TRIVADIS" -eq 1 ]; then
    :   # tvdformat formats the whole work folder in one go
  elif [ "$SQLCL_METHOD" = buffer ]; then
    sqlcl_write "$SQLCL_CMD_FILE" "clear buffer"
    sqlcl_write "$SQLCL_CMD_FILE" "get $SQLCL_WORK/$SQLCL_N.sql nolist"
    sqlcl_write "$SQLCL_CMD_FILE" "format buffer"
    sqlcl_write "$SQLCL_CMD_FILE" "save $SQLCL_WORK/$SQLCL_N.fmt replace"
  else
    sqlcl_write "$SQLCL_CMD_FILE" "format file $SQLCL_WORK/$SQLCL_N.sql $SQLCL_WORK/$SQLCL_N.fmt"
  fi
done < "$SQLCL_FILE_LIST"
sqlcl_write "$SQLCL_CMD_FILE" "exit"

sqlcl_info "Target: ${SQLCL_DIR_TARG}"
sqlcl_info "JavaVM: $SQLCL_JAVA (VER:$SQLCL_JAVA_MAJOR)"
sqlcl_info "Config: ${SQLCL_RULES:-SQLcl built-in defaults}"
if [ "$SQLCL_TRIVADIS" -eq 1 ]; then
  sqlcl_info "Arbori: $SQLCL_ARBORI"
else
  sqlcl_info "Arbori: SQLcl built-in (custom Arbori needs -t)"
fi

# ---------------------------------------------------------------- run SQLcl
if [ "$SQLCL_TRIVADIS" -eq 1 ]; then
  sqlcl_info "Formatting $(wc -l < "$SQLCL_FILE_LIST") file(s), method: Trivadis ($(basename "$SQLCL_ARBORI"))..."
  # tvdformat replaces files in place: it works on the copies in the work folder.
  # The awk filter: drops harmless GraalVM engine warnings, shows the real file
  # names instead of the work copies, and records files skipped for syntax errors.
  SQLCL_SKIPPED=$SQLCL_WORK/skipped.lst
  SQLCL_TVD_LOG=$SQLCL_BASE/tvdformat_engine.log
  : > "$SQLCL_SKIPPED"
  "$SQLCL_JAVA" -jar "$SQLCL_TVD_JAR" \
      "$SQLCL_WORK" ext=sql xml="$SQLCL_RULES_COPY" arbori="$SQLCL_ARBORI" 2> "$SQLCL_TVD_LOG" \
    | awk -v w="$SQLCL_WORK/" -v sk="$SQLCL_SKIPPED" '
        NR == FNR { name[FNR] = $0; next }
        /^[[:space:]]*$/ { next }
        {
          line = $0
          while ((i = index(line, w)) > 0) {
            rest = substr(line, i + length(w))
            if (!match(rest, /^[0-9]+\.sql/)) break
            cur = substr(rest, 1, RLENGTH - 4)
            line = substr(line, 1, i - 1) name[cur] substr(rest, RLENGTH + 1)
          }
          if (line ~ /skipped\.[ \t]*$/ && cur != "") print cur > sk
          print line; fflush()
        }' "$SQLCL_FILE_LIST" - \
    | while IFS= read -r SQLCL_LINE; do sqlcl_info "$SQLCL_LINE"; done
  SQLCL_TVD_RC=${PIPESTATUS[0]}
  if [ "$SQLCL_TVD_RC" -ne 0 ]; then
    # a real failure: show what Java/the engine reported
    while IFS= read -r SQLCL_LINE; do sqlcl_info "$SQLCL_LINE"; done < "$SQLCL_TVD_LOG"
    sqlcl_die "tvdformat failed (exit code $SQLCL_TVD_RC)"
  fi
  [ -s "$SQLCL_TVD_LOG" ] && sqlcl_info "Engine messages: $SQLCL_TVD_LOG"
  SQLCL_N=0
  while IFS= read -r SQLCL_F; do
    SQLCL_N=$((SQLCL_N + 1))
    mv -f "$SQLCL_WORK/$SQLCL_N.sql" "$SQLCL_WORK/$SQLCL_N.fmt"
  done < "$SQLCL_FILE_LIST"
else
  sqlcl_info "Formatting $(wc -l < "$SQLCL_FILE_LIST") file(s), method: $SQLCL_METHOD..."
  sqlcl_run -S /nolog @"$SQLCL_CMD_FILE"
fi

# ---------------------------------------------------------------- apply results
SQLCL_CHANGED=0; SQLCL_SAME=0; SQLCL_FAILED=0; SQLCL_N=0
SQLCL_SKIPPED=${SQLCL_SKIPPED:-}
while IFS= read -r SQLCL_F; do
  SQLCL_N=$((SQLCL_N + 1))
  SQLCL_ABS=$(readlink -f "$SQLCL_F")
  SQLCL_OUT=$SQLCL_ABS.fmt
  if [ -s "${SQLCL_SKIPPED:-}" ] && grep -qx "$SQLCL_N" "$SQLCL_SKIPPED"; then
    sqlcl_info "Skipped: $SQLCL_F  (syntax error - see message above)"
    SQLCL_FAILED=$((SQLCL_FAILED + 1)); continue
  fi
  if [ -s "$SQLCL_WORK/$SQLCL_N.fmt" ]; then
    # keep the original line endings (Windows CRLF or Unix LF)
    if grep -q $'\r' "$SQLCL_ABS"; then
      tr -d '\r' < "$SQLCL_WORK/$SQLCL_N.fmt" | sed 's/$/\r/' > "$SQLCL_OUT"
    else
      tr -d '\r' < "$SQLCL_WORK/$SQLCL_N.fmt" > "$SQLCL_OUT"
    fi
  fi
  if [ ! -s "$SQLCL_OUT" ]; then
    sqlcl_info "Failed: $SQLCL_F  (no output - check syntax)"
    rm -f "$SQLCL_OUT"; SQLCL_FAILED=$((SQLCL_FAILED + 1)); continue
  fi
  if cmp -s "$SQLCL_ABS" "$SQLCL_OUT"; then
    rm -f "$SQLCL_OUT"; SQLCL_SAME=$((SQLCL_SAME + 1)); continue
  fi
  if [ "$SQLCL_DRY_RUN" -eq 1 ]; then
    sqlcl_info "Dry run initiated..."
    sqlcl_info "  From: $SQLCL_F"
    sqlcl_info "    To: $SQLCL_OUT"
  else
    cp -p "$SQLCL_ABS" "$SQLCL_ABS.bak" && cat "$SQLCL_OUT" > "$SQLCL_ABS" && rm -f "$SQLCL_OUT"
    sqlcl_info "Actual run initiated..."
    sqlcl_info "  Format: $SQLCL_F"
    sqlcl_info "  Backup: $SQLCL_F.bak"
  fi
  SQLCL_CHANGED=$((SQLCL_CHANGED + 1))
done < "$SQLCL_FILE_LIST"

sqlcl_info "Done: $SQLCL_CHANGED changed, $SQLCL_SAME already formatted, $SQLCL_FAILED failed."
[ "$SQLCL_FAILED" -eq 0 ]
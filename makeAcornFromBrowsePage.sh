#!/usr/bin/env bash
# Create a .csv spreadsheet of shows available on Acorn TV
#
# shellcheck disable=SC2317

# Prevent cascading or pipe failures
set -euo pipefail

# trap and locate errors that might arise from pipefail
trap 'printf "${ERROR} at or near line %s:\n\t%s\n" \
    "$LINENO" "$BASH_COMMAND" >&2' ERR

# trap ctrl-c and SIGTERM -- call cleanup and exit
trap 'cleanup; exit 130' INT
trap 'cleanup; exit 143' TERM
#
function cleanup() {
    stty sane
    printf "\n"
}

ERROR="\e[0;31m[Error]\e[0m"
WARNING="\e[0;33m[Warning]\e[0m"

# Make sure we are in the correct directory
DIRNAME=$(dirname "$0")
cd "$DIRNAME" || exit

# Make sort consistent between Mac and Linux
export LC_COLLATE="C"

# Create some timestamps
DATE_ID="-$(date +%y%m%d)"
LONGDATE="-$(date +%y%m%d.%H%M%S)"

# Use "-d" switch to output a "diffs" file useful for debugging
# Use "-s" switch to only output a summary. Delete any created files except anomalies and info
# Use "-t" switch to print "Totals" and "Counts" lines at the end of the spreadsheet
DEBUG="no"
SUMMARY="no"
PRINT_TOTALS="no"
while getopts ":dst" opt; do
    case $opt in
    d)
        DEBUG="yes"
        ;;
    s)
        SUMMARY="yes"
        ;;
    t)
        PRINT_TOTALS="yes"
        ;;
    \?)
        printf "Ignoring invalid option: -$OPTARG\n" >&2
        ;;
    esac
done

# Make sure we can execute curl.
if ! command -v curl >/dev/null; then
    printf "${ERROR} Can't run curl. Install curl and rerun this script.\n"
    printf "        To test, type:  curl -Is https://github.com/ | head -5\n"
    exit 1
fi

# Never let a stalled connection hang the run: Acorn sometimes accepts a request
# and then sends nothing. Every curl call below uses these limits (per transfer).
CURL_TIMEOUTS=(--connect-timeout 15 --max-time 45)

# Give up instead of grinding on for hours when Acorn is having a bad night
MAX_SKIPPED_SHOWS=25

# Make sure network is up and the Acorn TV site is reachable
BROWSE_URL="https://acorn.tv/browse/all"
if ! curl "${CURL_TIMEOUTS[@]}" -o /dev/null -Isf $BROWSE_URL; then
    printf "${ERROR} $BROWSE_URL isn't available, or your network is down.\n"
    printf "        Try accessing $BROWSE_URL in your browser.\n"
    exit 1
fi

# Required subdirectories
COLS="Acorn-columns"
BASELINE="Acorn-baseline"
mkdir -p $COLS $BASELINE

# File names are used in saveTodaysAcornFiles.sh
# so if you change them here, change them there as well
# They are named with today's date so running them twice
# in one day will only generate one set of results

# In the default case -- input, output, and baseline files have no date information.
#   but intermediate files have today's date $DATE_ID inserted before the file extension.
# Error and debugging files always have a LONGDATE of the execution time inserted.

# Error and debugging info (per run)
POSSIBLE_DIFFS="Acorn_diffs$LONGDATE.txt"
ERRORS="Acorn_anomalies$LONGDATE.txt"

# Final output spreadsheets
SHORT_SPREADSHEET="Acorn_TV_Shows$DATE_ID.csv"
LONG_SPREADSHEET="Acorn_TV_ShowsEpisodes$DATE_ID.csv"

# Basic URL files - all, episodes only, seasons only
SHOW_URLS="$COLS/show_urls$DATE_ID.txt"
EPISODE_URLS="$COLS/episode_urls$DATE_ID.txt"

# Intermediate working files
UNSORTED="$COLS/unsorted$DATE_ID.txt"
RAW_TITLES="$COLS/rawTitles$DATE_ID.txt"
UNIQUE_TITLES="Acorn_uniqTitles$DATE_ID.txt"
DURATION="$COLS/total_duration$DATE_ID.txt"

# Saved files used for comparison with current files
PUBLISHED_SHORT_SPREADSHEET="$BASELINE/spreadsheet.txt"
PUBLISHED_LONG_SPREADSHEET="$BASELINE/spreadsheetEpisodes.txt"
#
PUBLISHED_SHOW_URLS="$BASELINE/show_urls.txt"
PUBLISHED_EPISODE_URLS="$BASELINE/episode_urls.txt"
PUBLISHED_UNIQUE_TITLES="$BASELINE/uniqTitles.txt"
PUBLISHED_DURATION="$BASELINE/total_duration.txt"

# Filename groups used for cleanup
ALL_WORKING="$UNSORTED $RAW_TITLES $DURATION"
#
ALL_TXT="$UNIQUE_TITLES $EPISODE_URLS"
#
ALL_SPREADSHEETS="$SHORT_SPREADSHEET $LONG_SPREADSHEET"

# Cleanup any possible leftover files
# shellcheck disable=SC2086
rm -f $ALL_WORKING $ALL_TXT $ALL_SPREADSHEETS

if [ ! -e "$SHOW_URLS" ]; then
    printf "==> Downloading new $SHOW_URLS\n"
    curl -sS "${CURL_TIMEOUTS[@]}" $BROWSE_URL | grep '<a itemprop="url"' |
        sed -e 's+.*http+http+' -e 's+/">$++' |
        rg -v -f rg_Acorn_skip.rgx | sort -f >"$SHOW_URLS.tmp"
    mv "$SHOW_URLS.tmp" "$SHOW_URLS"
else
    printf "==> Using existing $SHOW_URLS\n"
fi

# Print header for possible errors from processing shows
printf "\n### Possible anomalies from processing shows are listed below.\n\n" >"$ERRORS"

# Report a skipped show page to both the terminal and $ERRORS, then keep going
function skipPage() {
    # INVOCATION: skipPage url reason
    printf "${WARNING} Skipping %s -- %s\n" "$1" "$2" >&2
    printf "==> Skipped show page %s -- %s\n" "$1" "$2" >>"$ERRORS"
}

# Download each show page separately so one bad page can't sink the whole run.
# Acorn sometimes sends a truncated page (e.g. cut off inside the numberOfSeasons
# meta tag), which used to make prettier reject the entire concatenated stream.
#
# Speed: almost all run time is network latency, one request at a time.
# Show pages and episode pages are now fetched PARALLEL at a time with curl --parallel
# (needs curl 7.66+; macOS ships 8.x). Acorn has no public catalog API: episode
# descriptions only exist on each episode's own page, so those pages are still
# fetched -- just concurrently, into $EPISODES_DIR, where the awk script reads them.
PARALLEL=8
PAGES_DIR=$(mktemp -d)
EPISODES_DIR="$PAGES_DIR/episodes"
mkdir -p "$EPISODES_DIR"
trap 'rm -rf "$PAGES_DIR"' EXIT

# Fetch every show page concurrently, recording the HTTP status of each
SHOW_CONFIG="$PAGES_DIR/shows.cfg"
SHOW_STATUS="$PAGES_DIR/shows.status"
while read -r url; do
    [ -z "$url" ] && continue
    printf 'url = "%s"\noutput = "%s/%s.html"\n' "$url" "$PAGES_DIR" "$(basename "$url")"
done <"$SHOW_URLS" >"$SHOW_CONFIG"
curl -sS --fail "${CURL_TIMEOUTS[@]}" --parallel --parallel-max "$PARALLEL" \
    -w '%{http_code} %{url_effective}\n' -K "$SHOW_CONFIG" >"$SHOW_STATUS" || true

# Print the reason a downloaded show page is unusable, or nothing if it's good
function pageProblem() {
    # INVOCATION: pageProblem url page
    if ! grep -qxF "200 $1" "$SHOW_STATUS" || [ ! -s "$2" ]; then
        printf "download failed"
    elif ! grep -qi '</html>' "$2"; then
        printf "page is truncated (no closing </html>)"
    # A page cut off mid-tag sometimes has a whole second HTML page (a server error) appended
    elif [ "$(grep -ci '<!DOCTYPE' "$2" || true)" -gt 1 ]; then
        printf "page is truncated (server error page appended mid-page)"
    fi
}

GOOD_PAGES=()
SKIPPED_SHOWS=0
while read -r url; do
    [ -z "$url" ] && continue
    # Name each page after its show (e.g. wisting.html) so any prettier errors identify the show
    page="$PAGES_DIR/$(basename "$url").html"
    problem="$(pageProblem "$url" "$page")"
    if [ -n "$problem" ]; then
        # Parallel fetches occasionally get a cut-off HTTP/2 stream; retry once, on its own
        sleep 1
        rm -f "$page"
        curl -sS --fail "${CURL_TIMEOUTS[@]}" -w '%{http_code} %{url_effective}\n' \
            -o "$page" "$url" >>"$SHOW_STATUS" || true
        problem="$(pageProblem "$url" "$page")"
    fi
    if [ -n "$problem" ]; then
        skipPage "$url" "$problem"
        SKIPPED_SHOWS=$((SKIPPED_SHOWS + 1))
        if [ "$SKIPPED_SHOWS" -gt "$MAX_SKIPPED_SHOWS" ]; then
            printf "${ERROR} More than $MAX_SKIPPED_SHOWS show pages failed -- acorn.tv seems to be having problems.\n" >&2
            printf "        Try again later, when a few show pages load quickly in your browser.\n" >&2
            printf "==> Gave up: more than $MAX_SKIPPED_SHOWS show pages failed to download\n" >>"$ERRORS"
            exit 1
        fi
        continue
    fi
    GOOD_PAGES+=("$page")
done <"$SHOW_URLS"

if [ ${#GOOD_PAGES[@]} -eq 0 ]; then
    printf "${ERROR} No usable show pages were downloaded.\n" >&2
    exit 1
fi

# Format all good pages in one prettier run. If prettier still can't parse a page,
# it reports that file, skips it, and continues; we note it rather than quitting.
# --ignore-path /dev/null: otherwise a .gitignore/.prettierignore in this directory can mark
# the pages "ignored", and prettier then passes them through UNFORMATTED, which awk can't parse.
PRETTY="$PAGES_DIR/pretty.html"
prettier --parser html --ignore-path /dev/null "${GOOD_PAGES[@]}" >"$PRETTY" ||
    printf "==> prettier couldn't parse one or more show pages (see [error] lines above); they were skipped\n" |
    tee -a "$ERRORS" >&2

# Pre-fetch every episode page concurrently. The URL selection mirrors the episode
# rules in getAcornFrom-showPages.awk, and the cache file naming must match
# episodeCacheFile() there: acorn.tv/rebus/series1/the-falls -> rebus_series1_the-falls.html
# An episode missing from the cache is fetched by the awk script itself, as before.
awk '/^ {16}<a href="https:\/\/acorn.tv\// || /^ {18}href="https:\/\/acorn.tv\// {
        split($0, fld, "\"")
        url = fld[2]
        sub(/\/$/, "", url)
        file = url
        sub(/^https:\/\/acorn\.tv\//, "", file)
        gsub(/\//, "_", file)
        if (!(url in seen)) {
            seen[url] = 1
            printf("url = \"%s\"\noutput = \"%s/%s.html\"\n", url, dir, file)
        }
    }' dir="$EPISODES_DIR" "$PRETTY" >"$PAGES_DIR/episodes.cfg"
curl -s "${CURL_TIMEOUTS[@]}" --retry 2 --retry-max-time 90 \
    --parallel --parallel-max "$PARALLEL" -K "$PAGES_DIR/episodes.cfg" || true

awk -v ERRORS="$ERRORS" -v RAW_TITLES="$RAW_TITLES" -v EPISODE_URLS="$EPISODE_URLS" \
    -v DURATION="$DURATION" -v SHORT_SPREADSHEET="$SHORT_SPREADSHEET" \
    -v EPISODES_DIR="$EPISODES_DIR" \
    -f getAcornFrom-showPages.awk "$PRETTY" >"$UNSORTED"

# Stop with a clear message if awk found nothing, rather than failing confusingly further down
if [ ! -s "$UNSORTED" ] || [ ! -s "$RAW_TITLES" ]; then
    printf "${ERROR} No show data was parsed from the downloaded pages.\n" >&2
    printf "        Check that prettier formats them: prettier --parser html some_page.html | head\n" >&2
    printf "==> No show data was parsed from the downloaded pages.\n" >>"$ERRORS"
    exit 1
fi

# Field numbers returned by getAcornFrom-showPages.awk
#     1 Title    2 Seasons   3 Episodes   4 Duration   5 Description
titleCol="1"

# Print header for $LONG_SPREADSHEET
printf "Title\tSeasons\tEpisodes\tDuration\tDescription\n" >"$LONG_SPREADSHEET"
# Create $LONG_SPREADSHEET sorted by title, not URL
sort -fu --key=4 --field-separator=\" "$UNSORTED" >>"$LONG_SPREADSHEET"
rm -f "$UNSORTED"

# Generate $SHORT_SPREADSHEET
mv "$SHORT_SPREADSHEET" "$UNSORTED"
# Output $SHORT_SPREADSHEET header
printf "Title\tSeasons\tEpisodes\tDuration\tDescription\n" >"$SHORT_SPREADSHEET"
# Output $SHORT_SPREADSHEET body sorted by title, not URL
sort -fu --key=4 --field-separator=\" "$UNSORTED" >>"$SHORT_SPREADSHEET"
rm -f "$UNSORTED"

# Sort the titles produced by getAcornFrom-showPages.awk
sort -fu "$RAW_TITLES" >"$UNIQUE_TITLES"
rm -f "$RAW_TITLES"
# Sort episode URLs produced by getAcornFrom-showPages.awk
mv "$EPISODE_URLS" "$UNSORTED"
sort -fu "$UNSORTED" >"$EPISODE_URLS"
rm -f "$UNSORTED"

# Print shell script stats to compare against awk script stats
numShows=$(cut -d / -f 4 "$EPISODE_URLS" | sort -u | wc -l)
numSeasons=$(cut -d / -f 4-5 "$EPISODE_URLS" | sort -u | wc -l)
numEpisodes=$(cut -d / -f 4- "$EPISODE_URLS" | sort -u | wc -l)
numMovies=$(cut -d / -f 5 "$EPISODE_URLS" | rg -c -f rg_Acorn_MovieTypes.rgx)
printf "\nIn %s\n" "$(basename "$0")"
printf "    Processed %d movies, %d shows, %d seasons, %d episodes\n" \
    "$numMovies" "$numShows" "$numSeasons" "$numEpisodes"

# Shortcut for printing file info (before adding totals)
function printAdjustedFileInfo() {
    # Print filename, size, date, number of lines
    # Subtract lines to account for headers or trailers, 0 for no adjustment
    #   INVOCATION: printAdjustedFileInfo filename adjustment
    numlines=$(($(sed -n '$=' "$1") - $2))
    ls -loh "$1" |
        awk -v nl=$numlines '{ printf ("%-45s%6s%6s %s %s %8d lines\n", $8, $4, $5, $6, $7, nl); }'
}

# Output some stats, adjust by 1 if header line is included.
printf "\n==> Stats from downloading and processing raw sitemap data:\n"
printAdjustedFileInfo "$LONG_SPREADSHEET" 1
printAdjustedFileInfo "$EPISODE_URLS" 0
printAdjustedFileInfo "$SHOW_URLS" 0
printAdjustedFileInfo "$SHORT_SPREADSHEET" 1
printAdjustedFileInfo "$UNIQUE_TITLES" 0

# Shortcut for adding totals to spreadsheets
function addTotalsToSpreadsheet() {
    # Add labels in column A
    # Add totals formula in remaining columns
    colNames=ABCDEFGHIJKLMNOPQRSTU
    ((lastRow = $(sed -n '$=' "$1")))
    ((numCountA = $(head -1 "$1" | awk -F"\t" '{print NF}') - 1))
    TOTAL="Non-blank values"
    for ((i = 1; i <= numCountA; i++)); do
        x=${colNames:i:1}
        TOTAL+="\t=COUNTA(${x}2:${x}$lastRow)"
    done
    printf "$TOTAL\n" >>"$1"
    #
    case "$2" in
    sum)
        printf "Total seasons & episodes\t=SUM(B2:B$lastRow)\t=SUM(C2:C$lastRow)\t=SUM(D2:D$lastRow)\n" >>"$1"
        ;;
    total)
        TXT_TOTAL=$(cat "$DURATION")
        printf "Total seasons & episodes\t=SUM(B2:B$lastRow)\t=SUM(C2:C$lastRow)\t$TXT_TOTAL\n" >>"$1"
        ;;
    *)
        printf "==> Bad parameter: addTotalsToSpreadsheet \"$2\" $1\n" >>"$ERRORS"
        ;;
    esac
}

# Output spreadsheet footer if totals requested
# Either sum or use computed totals from $DURATION
if [ "$PRINT_TOTALS" = "yes" ]; then
    addTotalsToSpreadsheet "$SHORT_SPREADSHEET" "total"
    addTotalsToSpreadsheet "$LONG_SPREADSHEET" "sum"
fi

# Look for any leftover HTML character codes or other problems
# shellcheck disable=SC2086
probs="$(rg -c --sort path -f rg_problems.rgx \
    $ALL_TXT $ALL_SPREADSHEETS || true)"
if [ -n "$probs" ]; then
    {
        printf "\n==> Possible formatting problems:\n"
        printf "    $probs\n"
        printf "==> For more details:\n"
        printf "    rg -f rg_problems.rgx Acorn_[Tu]*$DATE_ID*\n\n"
    } >>"$ERRORS"
fi
#
# Also send to stdout
# shellcheck disable=SC2086
probs="$(rg -c --color ansi --sort path -f rg_problems.rgx \
    $ALL_TXT $ALL_SPREADSHEETS || true)"
if [ -n "$probs" ]; then
    printf "\n==> Possible formatting problems:\n"
    printf "    $probs\n"
    printf "==> For more details:\n"
    printf "    rg -f rg_problems.rgx Acorn_[Tu]*$DATE_ID*\n\n"
fi

# If we don't want to create a "diffs" file for debugging, exit here
if [ "$DEBUG" != "yes" ]; then
    if [ "$SUMMARY" = "yes" ]; then
        # shellcheck disable=SC2086
        rm -f $ALL_WORKING $ALL_TXT $ALL_SPREADSHEETS
    fi
    exit
fi

# Shortcut for checking differences between two files.
# checkdiffs basefile newfile
function checkdiffs() {
    printf "\n"
    if [ ! -e "$2" ]; then
        printf "==> $2 does not exist. Skipping diff.\n"
        return 1
    fi
    if [ ! -e "$1" ]; then
        # If the basefile file doesn't yet exist, assume no differences
        # and copy the newfile to the basefile so it can serve
        # as a base for diffs in the future.
        printf "==> $1 does not exist. Creating it, assuming no diffs.\n"
        cp -p "$2" "$1"
    else
        # first the stats
        printf "./whatChanged \"$1\" \"$2\"\n"
        diff -u "$1" "$2" | diffstat -sq \
            -D "$(cd "$(dirname "$2")" && pwd -P)" |
            sed -e "s/ 1 file changed,/==>/" -e "s/([+-=\!])//g"
        # then the diffs
        if cmp --quiet "$1" "$2"; then
            printf "==> No diffs found.\n"
        else
            diff -U 0 "$1" "$2" | awk -f formatUnifiedDiffOutput.awk
        fi
    fi
}

# Preserve any possible errors for debugging
# shellcheck disable=SC2086
cat >>$POSSIBLE_DIFFS <<EOF
==> ${0##*/} completed: $(date)

### Any duplicate titles?
$(grep "=HYPERLINK" $SHORT_SPREADSHEET | cut -f $titleCol | uniq -d)

### Check the diffs to see if any changes are meaningful
$(checkdiffs $PUBLISHED_UNIQUE_TITLES $UNIQUE_TITLES)
$(checkdiffs $PUBLISHED_SHOW_URLS $SHOW_URLS)
$(checkdiffs $PUBLISHED_SHORT_SPREADSHEET $SHORT_SPREADSHEET)
$(checkdiffs $PUBLISHED_DURATION $DURATION)
$(checkdiffs $PUBLISHED_EPISODE_URLS $EPISODE_URLS)
$(checkdiffs $PUBLISHED_LONG_SPREADSHEET $LONG_SPREADSHEET)

### Any funny stuff with file lengths?

$(wc $ALL_TXT $ALL_SPREADSHEETS)

EOF

if [ "$SUMMARY" = "yes" ]; then
    # shellcheck disable=SC2086
    rm -f $ALL_WORKING $ALL_TXT $ALL_SPREADSHEETS
fi

exit

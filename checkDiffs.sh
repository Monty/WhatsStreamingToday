#!/usr/bin/env bash
# Diff the most recent two anomalies files and view the most recent diffs
# from Acorn, BritBox, MHz and OPB updates. Offer to save today's files.

# Make sure we are in the correct directory
DIRNAME=$(dirname "$0")
cd "$DIRNAME" || exit

source waitUntil.function

ACORN_ANOMS=$(find Acorn_anomalies-*txt | tail -1)
ACORN_ANOMS_OLD=$(find Acorn_anomalies-*txt | tail -2 | head -1)
ACORN_DIFFS=$(find Acorn_diffs-*txt | tail -1)
#
BBOX_ANOMS=$(find BBox_anomalies-*txt | tail -1)
BBOX_ANOMS_OLD=$(find BBox_anomalies-*txt | tail -2 | head -1)
BBOX_DIFFS=$(find BBox_diffs-*txt | tail -1)
#
MHZ_ANOMS=$(find MHz_anomalies-*txt | tail -1)
MHZ_ANOMS_OLD=$(find MHz_anomalies-*txt | tail -2 | head -1)
MHZ_DIFFS=$(find MHz_diffs-*txt | tail -1)
#
OPB_ANOMS=$(find OPB_anomalies-*txt | tail -1)
OPB_ANOMS_OLD=$(find OPB_anomalies-*txt | tail -2 | head -1)
OPB_DIFFS=$(find OPB_diffs-*txt | tail -1)

clear

tail -8 timeAllScripts.stdout.txt timeAllScripts.stderr.txt

# Check if makeOPB failed
rg -A 1 'makeOPB.sh -td|Error' timeAllScripts.stdout.txt

waitUntil -k
clear

./whatChanged "$ACORN_ANOMS_OLD" "$ACORN_ANOMS"
printf -- "---\n"
rg -Ni 'no episode|added|skipped' "$ACORN_ANOMS"
waitUntil -k
clear

./whatChanged "$BBOX_ANOMS_OLD" "$BBOX_ANOMS"
printf -- "---\n"
rg -Ni 'no episode|added|skipped' "$BBOX_ANOMS"
waitUntil -k
clear

./whatChanged "$MHZ_ANOMS_OLD" "$MHZ_ANOMS"
rg -Ni 'no episode|added|skipped' "$MHZ_ANOMS"
printf -- "---\n"
waitUntil -k
clear

./whatChanged "$OPB_ANOMS_OLD" "$OPB_ANOMS"
printf -- "---\n"
rg -Ni 'no episode|added|skipped' "$OPB_ANOMS"
waitUntil -k
clear

view "$ACORN_DIFFS" "$BBOX_DIFFS" "$MHZ_DIFFS" "$OPB_DIFFS"

if waitUntil -cs "Save today's files for ALL services?"; then
    printf "==> Saving today's files...\n\n"
    ./saveTodaysAcornFiles.sh
    ./saveTodaysBBoxFiles.sh
    ./saveTodaysMHzFiles.sh
    ./saveTodaysOPBFiles.sh
else
    printf "==> Today's files not saved!\n"
    printf "Use these commands to save individual services:\n"
    cat <<EOF
  ./saveTodaysAcornFiles.sh
  ./saveTodaysBBoxFiles.sh
  ./saveTodaysMHzFiles.sh
  ./saveTodaysOPBFiles.sh

EOF
fi

# Helper for converting Netflix "viewing activity" into URL and title pairs
#
# Prints each URL and title on two consecutive lines, followed by a blank line,
# ready to edit and paste into watched.txt for generateLinkFrom-text.awk
#

# Netflix's page source has used two layouts, both handled:
#
# Current (seen Dec 2026):
# <a data-uia="viewing-activity-page+list-item+description+title-link" ... href="https://www.netflix.com/title/82816770">Michael Che: Shot in Minnesota
#
# Older:
# <a href="/title/80988960" data-reactid="68">Death in Paradise: Season 6: &quot;Man Overboard, Part 2&quot;
# <a href="/title/80170369" data-reactid="124">Ugly Delicious: Season 1: &quot;Pizza&quot;
# <a href="/title/80190361" data-reactid="100">Hinterland: Season 3: &quot;Episode 2&quot;

# INVOCATION:
#    Browse to https://www.netflix.com/settings/viewed
#    Save as 'Page Source'
#    awk -f generateLinksFrom-NetflixActivityPage.awk ~/Downloads/Netflix.html
BEGIN {
    RS = "<"
    # print 10 records unless overridden with "-v maxRecordsToPrint=<n>"
    if (maxRecordsToPrint == "") maxRecordsToPrint = 10
}

/^a .*href="[^"]*\/title\/[[:digit:]]+/ {
    split($0, fld, ">")
    title = fld[2]
    # A limited series has no season number, so treat it as season 1
    sub(/: Limited Series:/, ": Season 1:", title)
    match(title, ": Season [[:digit:]]+:")

    if (RLENGTH != -1) {
        title_start = substr(title, 1, RSTART - 1)
        season = sprintf(", S%02dE00,", substr(title, RSTART + 8, RLENGTH - 9))
        title_end = substr(title, RSTART + RLENGTH)
        title = title_start season title_end
    }

    # href can be relative or absolute, and is not always the first attribute
    match($0, /\/title\/[[:digit:]]+/)
    URL = substr($0, RSTART, RLENGTH)
    gsub(/&quot;/, "", title)
    gsub(/&#x27;|&#39;/, "'", title)
    gsub(/&amp;/, "\\&", title)
    printf("https://www.netflix.com%s\n%s\n\n", URL, title)
    recordsPrinted += 1

    if (recordsPrinted >= maxRecordsToPrint) exit
}

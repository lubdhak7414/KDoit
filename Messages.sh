#!/bin/sh
# SPDX-FileCopyrightText: 2026 KDoit contributors
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Extract translatable strings into po/kdoit.pot.
#
# Deliberately build-tool free, in the spirit of the rest of the project: this
# only needs gettext, no CMake and no ki18n plumbing. Every user-visible string
# is a plain i18n() call in contents/ui/*.qml.

set -e

basedir=$(cd "$(dirname "$0")" && pwd)
pofile="$basedir/po/kdoit.pot"

XGETTEXT=${XGETTEXT:-xgettext}

version=$(sed -n 's/.*"Version": *"\([^"]*\)".*/\1/p' "$basedir/metadata.json" | head -n 1)

# Run from the source root so the file references in the catalog stay relative
# (contents/ui/main.qml:123, not /home/you/KDoit/contents/ui/main.qml:123).
cd "$basedir"

"$XGETTEXT" \
    --from-code=UTF-8 \
    --language=JavaScript \
    --keyword=i18n \
    --keyword=i18n:1 \
    --package-name=KDoit \
    --package-version="${version:-unknown}" \
    --msgid-bugs-address=https://github.com/lubdhak7414/KDoit/issues \
    --copyright-holder="KDoit contributors" \
    --output="$pofile" \
    contents/ui/*.qml

echo "wrote $pofile"

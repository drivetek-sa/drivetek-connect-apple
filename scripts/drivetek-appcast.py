#!/usr/bin/env python3
"""Add one release to the Drivetek Connect Sparkle appcast.

Reads the existing appcast (if any), drops an item with the same
sparkle:version, puts the new item first and writes the result. The
signature and length come from Sparkle's sign_update, which prints
`sparkle:edSignature="..." length="..."`.

Used by .github/workflows/drivetek-macos-release.yml.
"""

import argparse
import email.utils
import os
import re
import sys
import xml.etree.ElementTree as ET

SPARKLE = "http://www.andymatuschak.org/xml-namespaces/sparkle"
ET.register_namespace("sparkle", SPARKLE)
ET.register_namespace("dc", "http://purl.org/dc/elements/1.1/")


def sparkle(tag):
    return f"{{{SPARKLE}}}{tag}"


def new_appcast(title, link):
    rss = ET.Element("rss", {"version": "2.0"})
    channel = ET.SubElement(rss, "channel")
    ET.SubElement(channel, "title").text = title
    ET.SubElement(channel, "link").text = link
    ET.SubElement(channel, "description").text = f"Updates for {title}"
    ET.SubElement(channel, "language").text = "en"
    return ET.ElementTree(rss)


def main():
    p = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    p.add_argument("--appcast", required=True, help="appcast.xml to update (created if missing)")
    p.add_argument("--signature", required=True, help="sign_update output for the archive")
    p.add_argument("--url", required=True, help="download URL of the archive")
    p.add_argument("--version", required=True, help="CFBundleVersion (sparkle:version)")
    p.add_argument("--short-version", required=True, help="CFBundleShortVersionString")
    p.add_argument("--minimum-system-version", required=True)
    p.add_argument("--release-notes", required=True, help="URL of the release notes page")
    p.add_argument("--title", default="Drivetek Connect")
    p.add_argument("--link", required=True, help="channel link")
    args = p.parse_args()

    sig = re.search(r'sparkle:edSignature="([^"]+)"', args.signature)
    length = re.search(r'length="(\d+)"', args.signature)
    if not sig or not length:
        sys.exit(f"cannot read a signature and length from: {args.signature!r}")

    if os.path.exists(args.appcast):
        tree = ET.parse(args.appcast)
    else:
        tree = new_appcast(args.title, args.link)
    channel = tree.getroot().find("channel")
    if channel is None:
        sys.exit(f"{args.appcast} has no <channel>")

    for item in channel.findall("item"):
        if item.findtext(sparkle("version")) == args.version:
            channel.remove(item)

    item = ET.Element("item")
    ET.SubElement(item, "title").text = f"Version {args.short_version}"
    ET.SubElement(item, "pubDate").text = email.utils.formatdate(usegmt=True)
    ET.SubElement(item, sparkle("version")).text = args.version
    ET.SubElement(item, sparkle("shortVersionString")).text = args.short_version
    ET.SubElement(item, sparkle("minimumSystemVersion")).text = args.minimum_system_version
    ET.SubElement(item, sparkle("fullReleaseNotesLink")).text = args.release_notes
    ET.SubElement(item, "enclosure", {
        "url": args.url,
        "type": "application/octet-stream",
        sparkle("edSignature"): sig.group(1),
        "length": length.group(1),
    })

    # New items go before the existing ones, after the channel metadata.
    items = channel.findall("item")
    index = list(channel).index(items[0]) if items else len(channel)
    channel.insert(index, item)

    ET.indent(tree, space="  ")
    tree.write(args.appcast, encoding="utf-8", xml_declaration=True)


if __name__ == "__main__":
    main()

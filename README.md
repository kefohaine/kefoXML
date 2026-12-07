# DSwiki-Indexer-macOS
macOS App for [DSwiki][https://www.gamebrew.org/wiki/DSwiki], an offline wiki reader for the Nintendo DS.

## Purpose
You have to dump your own wiki files with DSwiki's indexer, which only runs on Windows without user-friendly UI. My macOS application decompresses and indexes your wiki into a DSwiki dump locally and automatically.

## Features
- Decompress `.xml.bz2` files into `.xml` (with bzip2/libbzip2)
- Compress `.xml` files into `.xml.bz2` (with bzip2/libbzip2)
- Index `.xml` files into a compatible DSwiki data dump

## Instructions
- MediaWiki Content File Exports are public datasets of Wikipedia content. Download a dataset [here][https://dumps.wikimedia.org/other/mediawiki_content_current/]
- Download and run the macOS `.app` file from the latest release
- Import your `.bz2` file(s) in the app and start the conversion

## Sources
- [DSwiki on Gamebrew][https://www.gamebrew.org/wiki/DSwiki]
- [DSwiki on Google Code Archive][https://code.google.com/archive/p/dswiki/]
- [Meta-Wiki Data Dump Torrents][https://meta.wikimedia.org/wiki/Data_dump_torrents#Wikip%C3%A9dia_Fran%C3%A7ais_/_French_Wikipedia]
- [MediaWiki Content File Exports][https://dumps.wikimedia.org/other/mediawiki_content_history/readme.html]

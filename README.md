# X-Ray Plugin for KOReader

![Platform](https://img.shields.io/badge/platform-KOReader-green.svg)
![License](https://img.shields.io/badge/license-MIT-yellow.svg)
![Status](https://img.shields.io/badge/status-active-brightgreen.svg)
[![liberapay](https://img.shields.io/liberapay/patrons/ultimatejimmy.svg?logo=liberapay)](https://liberapay.com/ultimatejimmy)
[!["Buy Me A Coffee"](https://img.shields.io/badge/-buy_me_a%C2%A0coffee-gray?logo=buy-me-a-coffee)](https://www.buymeacoffee.com/ultimatejimmy)
[![ko-fi](https://shields.io/badge/kofi-Support-ff5f5f?logo=ko-fi&style=flat)](https://ko-fi.com/G0J627UAY9)

This plugin brings Kindle-style X-Ray features to KOReader. It uses AI to track characters, build plot timelines, and provide insights while you read.

<p align="center">
  <img src="https://github.com/ultimatejimmy/koreader-xray-plugin/wiki/img/menu_main.png" width="45%" />
  <img src="https://github.com/ultimatejimmy/koreader-xray-plugin/wiki/img/character_detail.png" width="45%" />
</p>

## What it does

- **AI-Powered Insights**: Supports Google Gemini, OpenAI, **DeepSeek**, **Claude**, and **Custom API** providers (like OpenRouter).
- **Phone & PC Quick Setup**: Set API keys in seconds via QR code scanning or web browser with end-to-end zero-knowledge encryption, completely eliminating on-screen e-ink typing.
- **Character Tracking**: View bios and roles. Now supports **Merging Duplicates** with AI-consolidated summaries.
- **Customizable Detail**: Choose between short or long AI descriptions to fit your preference.
- **Linked Entries**: Automatically connect related characters and locations through smart cross-referencing.
- **Plot Timeline**: Keeps track of major events chapter by chapter, strictly sorted by physical page location for accuracy.
- **Story So Far (AI Recap)**: A spoiler-free AI recap of the plot up to your current page, built from the X-Ray timeline plus the text you read most recently. It can also offer itself automatically when you come back to a book after a break.
- **Historical Context**: Pulls real-world info for historical figures and locations.
- **Mention Scanning**: Find every occurrence of a character or location throughout the book, complete with page numbers and context snippets for quick navigation.
- **Spoiler Protection**: "Spoiler-free" mode only reads up to your current page so future twists aren't ruined.
- **Auto Fetching while you read**: Automatically fetches data in the background when you get to a new chapter.
- **X-Ray Mode & Inline Fetching**: Get instant lookups by tapping the "X-Ray" button in dictionary or selection popups. If an entity is missing, the plugin can fetch it on-the-fly using AI without requiring a full book scan.
- **Silent Weekly Updates**: Automatically checks for new plugin versions in the background once a week.
- **Offline First**: You only need internet to fetch the data. After that, it's saved locally.
- **Multilingual**: Available in English, German, French, Spanish, Brazilian Portuguese, Russian, Ukrainian, Turkish, Simplified Chinese, Dutch, Hungarian, Polish, Indonesian, Arabic, Italian, Serbian, Slovak, Czech, and Japanese.

## Documentation

For full setup instructions and a deep dive into features, check out the **[GitHub Wiki](https://github.com/ultimatejimmy/koreader-xray-plugin/wiki)**.

- **[Get Started](https://github.com/ultimatejimmy/koreader-xray-plugin/wiki/01.-Get-Started)**: Installation and API key setup.
- **[Core Content & Features](https://github.com/ultimatejimmy/koreader-xray-plugin/wiki/02.-Core-Features)**: Characters, Timeline, Glossary, and Series recap.
- **[Lookups & Navigation](https://github.com/ultimatejimmy/koreader-xray-plugin/wiki/03.-Lookups-&-Navigation)**: In-text lookups, footnote popup UI, Gestures, and Mention scanning.
- **[Data Management & Settings](https://github.com/ultimatejimmy/koreader-xray-plugin/wiki/04.-Data-Management)**: Merging duplicates, verbosity settings, and language localization.
- **[AI Providers & Models](https://github.com/ultimatejimmy/koreader-xray-plugin/wiki/05.-AI-Providers-&-Models)**: Supported APIs, models, and reasoning effort.
- **[Spoiler Protection](https://github.com/ultimatejimmy/koreader-xray-plugin/wiki/06.-Spoiler-Protection)**: How we keep the story safe.
- **[Fetching Data](https://github.com/ultimatejimmy/koreader-xray-plugin/wiki/07.-Fetching)**: Background fetching, manual fetching, and targeted lookups.
- **[Advanced Configuration & Maintenance](https://github.com/ultimatejimmy/koreader-xray-plugin/wiki/09.-Advanced-Usage)**: Custom endpoints, config files, formats, logs, and maintenance tools.
- **[External Data Format (`xray_cache.json`)](docs/EXTERNAL_DATA_FORMAT.md)**: JSON schema and overwrite-protection specification for third-party connectors and scripts.

## Support me

[ko-fi](https://ko-fi.com/G0J627UAY9)

[liberapay](https://liberapay.com/ultimatejimmy)  

[Buy me a coffee](https://www.buymeacoffee.com/ultimatejimmy)


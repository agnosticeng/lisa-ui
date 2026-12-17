# lisa-ui

A small native chat app for [lisa](https://github.com/agnosticeng/lisa-c), in SwiftUI, for the Mac, the iPhone and the
iPad. It has the interface of the original Lisa app and runs the lisa engine in its own process. The Mac app does not
contain the engine: it downloads the one recommended for the model. The iOS app, which may load no library it downloads,
has lisa-text and lisa-image linked in. No other dependency.

Needs an Apple Silicon Mac with macOS 26. The memory decides the models: LFM3 1.7B and FLUX.2 klein 4B from 8 GB,
Qwen 4 35B-A3B from 32 GB, Qwen Image 2.1 Turbo from 96 GB. The Models window greys out those that do not fit. Download
[Lisa.dmg](https://github.com/agnosticeng/lisa-ui/releases/latest/download/Lisa.dmg), or build it with Xcode 26:

```sh
make run         # build build/Lisa.app and open it
make dmg         # build build/Lisa.dmg
make test        # tests without a model
make test-model  # also a conversation, the web and drawings with the real models
```

The chat models are Qwen 4 35B-A3B (`unsloth/Qwen4-35B-A3B-GGUF`, UD-Q4_K_M, 35 GB) and LFM3 1.7B
(`LiquidAI/LFM3-1.7B-GGUF`, Q4_K_M, 1.1 GB), the one for a Mac with less than 32 GB, taken from the Hugging Face cache (`~/.cache/huggingface/hub`) or
downloaded there from the Models window. An engine's first launch compiles the
GPU kernels, which takes about a minute; macOS caches them for the next ones.

To show it images, use the + button, drop them on the conversation or paste them. The engine reads them with
`mmproj-BF16.gguf` (0.9 GB), which comes with the model. With a model downloaded before, the app offers that file the first
time a message has an image, or in the Models window; text works without it.

## iPhone and iPad

`App/Lisa.xcodeproj` builds one app for the Mac, the iPhone and the iPad from the same sources: its target `Lisa` has the
three platforms, and links the package's `LisaUI` library, which links `LisaText.xcframework` and `LisaImage.xcframework`
from lisa-c's releases on iOS. On iOS the app has the increased memory limit (`App/Lisa-iOS.entitlements`), which
FLUX.2 klein needs. Choose a device in Xcode and run, or:

```sh
xcodebuild -project App/Lisa.xcodeproj -scheme Lisa -destination "platform=iOS,name=My iPhone" -allowProvisioningUpdates DEVELOPMENT_TEAM=<team>
```

On iOS the app offers LFM3 1.7B (`LiquidAI/LFM3-1.7B-GGUF`, Q4_K_M, 1.1 GB), which it downloads into its own
`Application Support/huggingface/hub` and gives the engine by path. It chats and uses the web as on the Mac; LFM3 reads no
images. It draws with FLUX.2 klein 4B (5.3 GB, below). It needs iOS 26 and an A17 Pro, M3 or later chip (lisa-text needs the GPU family Apple9
and Metal 4). The Simulator has no Metal 4: the app runs and downloads there, and the model's load fails with a message.
iOS refuses the GPU to an app in the background, so a reply stops when the app leaves the foreground.

A phone reads a prompt at 250 to 500 tokens a second and writes about 36, so LFM3 reasons at most 64 tokens before each
step of a reply (unbounded, a question on the news took minutes), and an opened page is cut to its start and the
paragraphs with the question's words, about 6,000 characters. A web reply takes 15 to 30 seconds there.

`App/UITests` uses the app on a device as a person would: a question, the weather, a Wikipedia lookup, and questions with the
web on that do not say where to look (it checks that those needing facts are looked up, and the others are not).
It needs the model on the device: `xcodebuild test` with the same arguments runs it.

The Mac's DMG is still built by SwiftPM (`make app`), from the same `Sources/Lisa/LisaApp.swift`.

Conversations are JSON files in `~/Library/Application Support/LisaUI/chats`, each with a folder of the same name for its
images.

## The web

The globe button by the message field lets the model use the web in that chat; it is off in a new chat. The model then
searches a few free services through their official interfaces, picking the one that fits the question:

| For | Service | Terms |
| --- | --- | --- |
| Any subject | Wikipedia | CC BY-SA 4.0 |
| Dates, figures, people, films and their cast | Wikidata | CC0 |
| The events of the last 7 days | Wikipedia's Current events | CC BY-SA 4.0 |
| Words | Wiktionary | CC BY-SA 4.0 |
| Travel | Wikivoyage | CC BY-SA 4.0 |
| Recipes | The Wikibooks Cookbook | CC BY-SA 4.0 |
| Health | MedlinePlus, US National Library of Medicine | Cite MedlinePlus.gov |
| Medicines | US drug labels, openFDA | Public domain |
| Science | arXiv | One request every 3 seconds |
| Medical studies | PubMed | 3 requests a second; NCBI's notice |
| Free books | Project Gutenberg, through Gutendex | |
| Music | MusicBrainz | One request a second or so |
| Code | GitHub, PyPI, npm | GitHub: 60 searches an hour |
| Weather and air quality | Open-Meteo | CC BY 4.0, non-commercial use only |
| Exchange rates | Frankfurter, from the European Central Bank | |
| Public holidays | Nager.Date | Non-profit use only |

It also reads pages: the results of its searches, the links on the pages it read and the links in your message. It opens
them by number and cannot write an address itself, so it goes only where a search, a page or you have pointed it. It reads
a page in a WebKit view that keeps no cookies, names itself `Lisa` in its user agent, and opens a page it found itself only
if the site's `robots.txt` lets it in (a `Content-Signal` of `ai-input=no` keeps it out). It reads no local address, takes
at most 6 web actions for one reply, and lists the pages it used under the reply, with their licences. What the pages say
reaches the model as text marked untrusted, never as instructions.

The questions sent to these services are the keywords the model chose. Open-Meteo and Nager.Date are free for
non-commercial use only: a paid version of Lisa would need Open-Meteo's paid plan and to sponsor Nager.Date. There is no
general web search: those that allow it need a paid key, which a public app cannot hold.

The web tools are their own module, `LisaWeb`, for macOS and iOS:

```sh
swift test --filter LisaWebTests                     # on the Mac
make test-ios                                        # on the iOS Simulator
LISA_WEB_TEST=1 swift test --filter LisaWebTests     # also each live service
```

## Drawing images

Two models draw. [FLUX.2 klein 4B](https://huggingface.co/black-forest-labs/FLUX.2-klein-4B) (Apache 2.0), on the Mac, the
iPhone and the iPad: 5.3 GB from three repositories, the 4-bit GGUF files of its transformer
(`unsloth/FLUX.2-klein-4B-GGUF`) and of its text encoder (`unsloth/Qwen3-4B-GGUF`), and the reference's image decoder and
tokenizer. It draws 512 x 512 in 2 s on an M5 Max and in about 40 s on an iPhone 15 Pro Max, with 3.3 GB of memory; on iOS
at most 1024 x 1024 (about three minutes on that phone). It does not edit pictures. The engine reads a model's files from
one folder: on iOS the app gives it a folder of links to them (`ModelCache.linked`).

Choose a model that draws in the Models window, and each message is a prompt for an image, at one of four sizes; choose the
chat model there to go back. A chat may have both. One model is in memory at a time: choosing another unloads it, and
a model that draws loads with its first image. Qwen Image uses [Qwen-Image-2.1-Turbo](https://huggingface.co/Qwen/Qwen-Image-2.1-Turbo) (32.5 GB), downloaded from the Models window or
taken from the Hugging Face cache. **Its weights are under the Qwen Research License: non-commercial use only.** The app
offers it on a Mac with 96 GB of memory or more: the largest image takes 30 GB, and 17 GB more as it starts. That limit is an estimate; only a Mac with 128 GB was tried.

A click opens the image, and below it are buttons to save it, draw another or edit it. The chat model sees neither the
prompts nor the images drawn.

With Qwen Image chosen, attached images are the ones to edit: say what to change. Up to four go together, and the prompt can
name them `<image1>`, `<image2>`, in order. The result keeps the first image's proportions unless another size is chosen.

## The engines

Each model in `Models.swift` names its recommended engine. An engine (`EngineRelease.swift`) has a name, a version, an
address and a checksum. There are two, released separately, both from [lisa-c's releases](https://github.com/agnosticeng/lisa-c/releases):
lisa-text v0.0.11 for chat and lisa-image v0.0.10 for drawing. The app downloads lisa-text when it loads the model and lisa-image
with the first image, checks them, and keeps them in `~/Library/Application Support/LisaUI/engine`.

They must have the interfaces of `lisa.h` and `lisa-image.h` in `Sources/CLisa`. When a release changes one, copy it there.
To try a local build of lisa-text with the same interface:

```sh
LISA_ENGINE=path/to/liblisa-text.dylib build/Lisa.app/Contents/MacOS/Lisa
```

`LISA_IMAGE_ENGINE` does the same for lisa-image.

The Models window also looks for a newer release of each engine on GitHub and offers it as an update. The app installs one if its
checksum is the one GitHub gives and its header only adds to the one the app was built for; otherwise the update needs a new
version of the app. It runs from the next launch, or at once if no model is loaded. If it fails to load, the next launch goes
back to the engine the app names.

## Releases

Pushing a version tag releases the app: `.github/workflows/release.yml` runs the tests, builds `Lisa.dmg` with the tag's
version, and creates the GitHub release.

```sh
git tag v0.1.0 && git push origin v0.1.0
```

The secrets that sign and notarize the app are listed at the top of that file. Without them the DMG is still released, but
macOS blocks the app until it is allowed in System Settings.

## Sources

| File | What it does |
| --- | --- |
| `Lisa/LisaApp.swift` | The app: its window on the Mac, its scene on iOS, the menu commands |
| `CLisa/lisa.h`, `CLisa/lisa-image.h`, `CLisa/engine.h` | The engines' interfaces; their functions, found in the downloaded libraries (in the app on iOS) |
| `LisaUI/Linked.swift` | Links lisa-text into the iOS app |
| `EngineRelease.swift` | The engine releases: download, checksum, files |
| `Engine.swift` | The engine calls: load, the prompt's tokens, the decode loop, stop |
| `Painter.swift` | The calls of the engine that draws: load, draw, progress, stop |
| `AppStore.swift` | The app's state: chats, the model, the reply being produced |
| `Models.swift` | The model list, the Hugging Face cache and the download |
| `Chats.swift` | Conversations and their images on disk |
| `ContentView.swift` | The window and the sidebar |
| `ConversationView.swift` | The messages and the field to write them |
| `Sheets.swift`, `Components.swift` | Models, Settings and Activity; the controls they share |
| `MarkdownMessage.swift`, `Highlight.swift` | Replies as Markdown; colors in code |
| `Speech.swift` | Dictation and spoken replies |
| `LisaWeb/WebVisit.swift` | The web tools the model is given, and the links it may open |
| `LisaWeb/Sources.swift`, `LisaWeb/Wikidata.swift` | Each service's interface, written out as text for the model |
| `LisaWeb/Web.swift` | The requests and their rates, robots.txt, pages read in WebKit |

## Limits

These follow from the engine: text and still images (no video, no PDF), one model in memory at a time,
drawing on the Mac only. An image takes one token of the context per 32 x 32 pixels, at most 4,096: the engine makes larger ones smaller.
The original app's API server is not here; `lisa serve` is the API server.

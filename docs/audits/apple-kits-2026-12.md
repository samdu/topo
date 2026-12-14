# Apple's kits and `topo`: the map, December 2026

Every technology in Apple's developer documentation index, sorted by what it is to the `topo` command the guest runs (`docs/guest.md`, *The tool service*), and, for each kit a phone app can use on a person's behalf, its endpoints one a row with the `topo` form that reaches each. Read against the tree at `95d333b` plus the tools and subcommands this audit's own change adds, which are marked.

## What was counted

**The list** is Apple's own: the 399 technologies in `https://developer.apple.com/tutorials/data/documentation/technologies.json` as fetched on 2026-12-12, in Apple's seven groups (App Frameworks 52, App Services 129, Developer Tools 26, Graphics and Games 35, Media 49, System 85, Web 23). Issue 694 names an earlier framework audit as the list, in a notes folder outside this repository; that file was not read for this one, so the two may sort a kit differently.

**An endpoint** is one thing a kit lets an app do or read for the person, named by the call that does it: "the events in a span", not each property of `EKEvent`. A row is one endpoint. Apple publishes no list at that grain, so the rows are this audit's reading of each kit; the count of rows is a count of that reading and not of Apple's symbols.

**Mapped** means a form of `topo` reaches the endpoint, with the file that answers it. Each row has one state:

| State | Meaning |
|---|---|
| mapped | a `topo` form reached it at `95d333b` |
| mapped here | a `topo` form added by the change this audit came with |
| open | a phone app can reach it and no `topo` form does; the form given is a proposal |
| ruling | it edits or deletes a record of the person's, reaches another person, or opens a page or another app. No plan names it, and a tool that does one of those with no plan naming it is a defect (`CLAUDE.md`, *The tool service*), so it waits for a decision and not for code |
| gated | Apple grants it by entitlement to few, or it wants hardware nobody has named |
| not for topo | the kit has no such call, or a rule of Topo's keeps it out |

## The count

| | Technologies |
|---|---|
| Reached by a `topo` tool | 16 |
| A phone app can reach them, no `topo` form yet | 32 |
| Used by Topo for its own running | 17 |
| Not a `topo` endpoint | 334 |
| **All** | **399** |

| Endpoints | In the 16 reached kits | In the 32 candidate kits | All |
|---|---|---|---|
| mapped | 52 | 0 | 52 |
| mapped here | 18 | 0 | 18 |
| open | 53 | 52 | 105 |
| ruling | 21 | 11 | 32 |
| gated | 3 | 5 | 8 |
| not for topo | 7 | 3 | 10 |
| **All** | **154** | **71** | **225** |

So 70 of 225 endpoint rows have a `topo` form (52 before this change, 18 added by it). Of the rows a form could be written for today with no ruling and no grant from Apple (175), 70 are written. 32 wait on a ruling, 8 on Apple or hardware, and 10 are not for `topo`.

## Kits `topo` reaches

The tools here are the phone's (`Apps/Topo/Tools/`); `topo calendar` and `topo reminders` are the hub's too, and `topo notes` is the hub's alone (`docs/hub.md`). `topo look`, `topo voice`, `topo context`, `topo perf`, `topo github`, `topo secret` and the hub's `topo devices`, `topo device` and `topo inbox` reach Topo's own state and no Apple kit, so they have no rows.

### EventKit

`topo calendar`, `topo reminders`, `Apps/Shared/EventKitTools.swift:339, :147`. On the phone and on the hub. Full access to events and to reminders, asked at a tool's own call. 12 of 24 rows mapped.

| State | Endpoint | Apple's call | `topo` form |
|---|---|---|---|
| mapped | Events in a span | `predicateForEvents(withStart:end:calendars:)`, `events(matching:)` | `topo calendar [--from DATE] [--to DATE] [--calendar NAME]` |
| mapped | The same as lines that hold still, for an inbox source | the same | `topo calendar --watch [--from DATE] [--to DATE] [--calendar NAME]` |
| mapped | The calendars and their accounts | `calendars(for: .event)` | `topo calendar calendars` |
| mapped | Add an event | `EKEvent`, `save(_:span:commit:)` | `topo calendar add TITLE --start DATE --end DATE [--all-day] [--calendar NAME] [--location TEXT] [--notes TEXT]` |
| mapped here | One event whole: who is invited and what each answered, the organizer, when it repeats, alarms, link, notes | `calendarItem(withIdentifier:)`, `EKParticipant`, `EKRecurrenceRule`, `EKAlarm` | `topo calendar show ID` |
| open | One occurrence of a repeating event (today `show` gives the series' first) | `events(matching:)` narrowed to the day | `topo calendar show ID --on DATE` |
| open | An event added with a repeat, an alarm or a link | `EKRecurrenceRule`, `EKAlarm`, `url` | `topo calendar add … [--repeat RULE] [--alarm SPAN] [--url URL]` |
| open | An event added at a place Maps knows | `EKStructuredLocation` | `topo calendar add … --at LAT,LON` |
| ruling | Change an event | `save(_:span:commit:)` on a fetched event | `topo calendar edit ID …` |
| ruling | Delete an event | `remove(_:span:commit:)` | `topo calendar delete ID` |
| ruling | Make or remove a calendar | `EKCalendar`, `saveCalendar(_:commit:)`, `removeCalendar(_:commit:)` | `topo calendar calendars add NAME` |
| not for topo | Answer an invitation | EventKit has no call for it: a participant's status is read-only | none |
| mapped | Reminders not yet done, soonest first | `predicateForIncompleteReminders(withDueDateStarting:ending:calendars:)`, `fetchReminders(matching:)` | `topo reminders [--all] [--list NAME] [--due-before DATE]` |
| mapped | Reminders done | `predicateForCompletedReminders(withCompletionDateStarting:ending:calendars:)` | `topo reminders --done` |
| mapped | The same as lines that hold still | the same | `topo reminders --watch [--list NAME]` |
| mapped | The lists and their accounts | `calendars(for: .reminder)` | `topo reminders lists` |
| mapped | Add a reminder | `EKReminder`, `save(_:commit:)` | `topo reminders add TITLE [--list NAME] [--due DATE] [--notes TEXT]` |
| mapped | Mark a reminder done | `isCompleted` | `topo reminders done ID` |
| mapped here | One reminder whole: priority, when it repeats, alarms, link, notes | `calendarItem(withIdentifier:)` | `topo reminders show ID` |
| open | A reminder added with a priority, a repeat, an alarm or a link | `priority`, `EKRecurrenceRule`, `EKAlarm` | `topo reminders add … [--priority high\|medium\|low] [--repeat RULE] [--alarm DATE]` |
| open | A reminder that fires on arriving at or leaving a place | `EKAlarm.structuredLocation`, `proximity` | `topo reminders add … --arriving LAT,LON` or `--leaving LAT,LON` |
| ruling | Change a reminder, or mark one not done | `save(_:commit:)` on a fetched reminder | `topo reminders edit ID …`, `topo reminders undone ID` |
| ruling | Delete a reminder | `remove(_:commit:)` | `topo reminders delete ID` |
| ruling | Make or remove a list | `EKCalendar`, `saveCalendar(_:commit:)` | `topo reminders lists add NAME` |

### Contacts

`topo contacts`, `Apps/Topo/Tools/ContactsTool.swift:53`. Read only. 5 of 15 rows mapped.

| State | Endpoint | Apple's call | `topo` form |
|---|---|---|---|
| mapped | Find people by name, phone number or email address | `CNContact.predicateForContacts(matchingName:)`, `…(matching: CNPhoneNumber)`, `…(matchingEmailAddress:)` | `topo contacts search QUERY` |
| mapped | One card: phones, emails, birthday, addresses | `unifiedContact(withIdentifier:keysToFetch:)` | `topo contacts show ID` |
| mapped here | The rest of the card: nickname, job, department, links, other dates, related people, profiles | the same, with those keys | `topo contacts show ID` |
| mapped here | The groups the person keeps, with the account | `groups(matching:)`, `containers(matching:)` | `topo contacts groups` |
| mapped here | Who is in a group | `CNContact.predicateForContactsInGroup(withIdentifier:)` | `topo contacts group ID` |
| open | Every contact, a page at a time | `enumerateContacts(with:usingBlock:)` | `topo contacts list [--limit N]` |
| open | A contact's picture, copied into the guest's home | `thumbnailImageData`, `imageData` | `topo contacts photo ID` |
| open | A card as a vCard file | `CNContactVCardSerialization.data(with:)` | `topo contacts export ID` |
| open | The person picks a card, with no permission asked (Contacts UI) | `CNContactPickerViewController` | `topo contacts pick` |
| open | What changed since the last look | `CNChangeHistoryFetchRequest` | `topo contacts changes` |
| gated | The note on a card | `CNContactNoteKey`, which wants the `com.apple.developer.contacts.notes` entitlement from Apple | `topo contacts show ID` |
| ruling | Add a contact | `CNSaveRequest.add(_:toContainerWithIdentifier:)` | `topo contacts add …` |
| ruling | Change a contact | `CNSaveRequest.update(_:)` | `topo contacts edit ID …` |
| ruling | Delete a contact | `CNSaveRequest.delete(_:)` | `topo contacts delete ID` |
| ruling | Make, fill or remove a group | `CNSaveRequest.add(_: CNMutableGroup, …)`, `addMember(_:to:)` | `topo contacts group add …` |

### User Notifications

`topo notify`, `Apps/Topo/Tools/NotifyTool.swift:53`. Topo's own notifications alone: no app can read another app's. 5 of 15 rows mapped.

| State | Endpoint | Apple's call | `topo` form |
|---|---|---|---|
| mapped | A notification now, at a moment, or after a span | `UNMutableNotificationContent`, `UNTimeIntervalNotificationTrigger`, `UNCalendarNotificationTrigger`, `add(_:)` | `topo notify TITLE [BODY] [--at DATE \| --in SPAN]` |
| mapped | The ones pending | `pendingNotificationRequests()` | `topo notify list` |
| mapped | Cancel one pending | `removePendingNotificationRequests(withIdentifiers:)` | `topo notify cancel ID` |
| mapped here | The ones shown and still in Notification Center | `deliveredNotifications()` | `topo notify delivered` |
| mapped here | What the person allows: alerts, sound, the lock screen, summaries, previews | `notificationSettings()` | `topo notify settings` |
| open | Take a shown one out of Notification Center | `removeDeliveredNotifications(withIdentifiers:)` | `topo notify clear [ID]` |
| open | A notification that repeats | `UNCalendarNotificationTrigger(dateMatching:repeats: true)` | `topo notify … --every DAYS` |
| open | A notification on arriving at or leaving a place | `UNLocationNotificationTrigger` | `topo notify … --arriving LAT,LON [--radius M]` |
| open | Buttons that hand Topo words as a turn, and a typed answer | `UNNotificationCategory`, `UNNotificationAction`, `UNTextInputNotificationAction` | `topo notify … --tell WORDS [--button-text TEXT]`, as `topo timer` has |
| open | A picture on the notification | `UNNotificationAttachment` | `topo notify … --image PATH` |
| open | How loudly it arrives: passive, active or time sensitive | `interruptionLevel` (time sensitive wants its capability) | `topo notify … --level passive\|active\|time-sensitive` |
| open | Grouping in Notification Center | `threadIdentifier` | `topo notify … --thread NAME` |
| open | The app icon's badge | `setBadgeCount(_:)` | `topo notify badge N` |
| gated | A critical alert that sounds through silent mode | an entitlement Apple grants to few | none |
| not for topo | Other apps' notifications | no call exists | none |

### Core Location

`topo location`, `Apps/Topo/Tools/LocationTool.swift:39`. When-in-use permission, asked at the call. 3 of 8 rows mapped.

| State | Endpoint | Apple's call | `topo` form |
|---|---|---|---|
| mapped | Where the phone is: latitude, longitude, accuracy, the fix's age, approximate or exact | `CLLocationUpdate.liveUpdates()`, `accuracyAuthorization` | `topo location` |
| mapped | The place: one `places.json` names, or the nearest address | `CLGeocoder.reverseGeocodeLocation(_:)` | `topo location` |
| mapped here | Altitude, speed, course and floor, each only when measured | `CLLocation.altitude`, `speed`, `course`, `floor` | `topo location` |
| open | Which way the phone points | `CLLocationManager.startUpdatingHeading()`, `CLHeading` | `topo location heading` |
| open | Tell Topo on arriving at or leaving a place | `CLMonitor`, `CLCircularCondition` (wants Always permission to work with Topo closed) | `topo location watch NAME --tell WORDS` |
| open | The places the phone stopped at | `CLLocationManager.startMonitoringVisits()`, `CLVisit` (Always permission) | `topo location visits` |
| open | An exact fix once, where the person allows only an approximate one | `requestTemporaryFullAccuracyAuthorization(withPurposeKey:)` | `topo location --exact` |
| gated | Nearby iBeacons | `CLBeaconIdentityCondition`: wants beacons to exist | none |

### MapKit

`topo maps`, `Apps/Topo/Tools/MapsTool.swift:236`. Location is asked only by a call that needs where the phone is. 4 of 10 rows mapped.

| State | Endpoint | Apple's call | `topo` form |
|---|---|---|---|
| mapped | Places matching words, near a point | `MKLocalSearch` | `topo maps search QUERY [--near LAT,LON] [--radius M] [--anywhere] [--limit N]` |
| mapped | A route and its steps | `MKDirections.calculate()` | `topo maps route --to LAT,LON\|here [--from …] [--by walking\|driving] [--depart DATE]` |
| mapped | Distance and travel time, transit included | `MKDirections.calculateETA()` | `topo maps eta --to LAT,LON\|here [--from …] [--by walking\|driving\|transit] [--depart DATE]` |
| mapped | A link the person can tap to open the place in Maps | a URL on Apple Maps' host, written as text | the `link` line of each answer |
| open | Places of one kind near a point, with no words | `MKLocalPointsOfInterestRequest`, `MKPointOfInterestFilter` | `topo maps search --category NAME` |
| open | A picture of a map, into the guest's home | `MKMapSnapshotter` | `topo maps snapshot LAT,LON [--span M]` |
| open | A street-level picture of a place | `MKLookAroundSceneRequest`, `MKLookAroundSnapshotter` | `topo maps look LAT,LON` |
| open | A place again by its id, with hours and phone | `MKMapItemRequest`, `MKMapItem.Identifier` | `topo maps place ID` |
| open | Typing suggestions for a place name | `MKLocalSearchCompleter` | `topo maps complete TEXT` |
| not for topo | Opening the Maps app | `MKMapItem.openInMaps(launchOptions:)`: `topo maps` opens nothing, by its rule | none |

### HomeKit

`topo home`, `Apps/Topo/Tools/HomeTool.swift:329`. One characteristic of one accessory per write; a widget sets a lock or a door only once the phone is unlocked. 5 of 12 rows mapped.

| State | Endpoint | Apple's call | `topo` form |
|---|---|---|---|
| mapped | Every accessory, by room, with what can be set | `HMHomeManager`, `HMHome.accessories`, `HMRoom` | `topo home` |
| mapped | One accessory: every characteristic and its value | `HMCharacteristic.readValue(completionHandler:)` | `topo home get ID` |
| mapped | Set one characteristic | `HMCharacteristic.writeValue(_:completionHandler:)` | `topo home set ID CHARACTERISTIC VALUE` |
| mapped | The scenes | `HMHome.actionSets` | `topo home scenes` |
| mapped | Run a scene | `HMHome.executeActionSet(_:completionHandler:)` | `topo home scene ID` |
| open | Zones and service groups | `HMHome.zones`, `HMHome.serviceGroups` | `topo home zones` |
| open | The automations there are, read only | `HMHome.triggers` | `topo home automations` |
| open | Tell Topo when a value changes (a door opens) | `enableNotification(_:completionHandler:)`, `HMAccessoryDelegate`: only while Topo runs | `topo home watch ID CHARACTERISTIC --tell WORDS` |
| open | A still from a camera | `HMCameraSnapshotControl.takeSnapshot()` | `topo home snapshot ID` |
| open | Who is home, and the hubs' state | `HMHome.homeAccessControl(for:)`, `HMHome.homeHubState` | `topo home status` |
| ruling | Make or change a scene or an automation | `HMHome.addActionSet(withName:…)`, `addTrigger(_:…)` | `topo home scene add …` |
| ruling | Add, rename or remove an accessory or a room | `HMHome.addAndSetupAccessories(…)`, `removeAccessory(_:…)` | none |

### PhotoKit

`topo photos`, `Apps/Topo/Tools/PhotosTool.swift:87`. Reads, and adds one new photo; changes none. 4 of 11 rows mapped.

| State | Endpoint | Apple's call | `topo` form |
|---|---|---|---|
| mapped | The albums | `PHAssetCollection.fetchAssetCollections(with:subtype:options:)` | `topo photos albums` |
| mapped | Photos and videos by album, date, kind, favourites | `PHAsset.fetchAssets(with:)`, `fetchAssets(in:options:)` | `topo photos search [--album ID] [--from DATE] [--to DATE] [--kind photo\|video] [--favorites] [--limit N]` |
| mapped | A copy of one photo in the guest's home | `PHImageManager.requestImage(for:targetSize:contentMode:options:resultHandler:)` | `topo photos export ID` |
| mapped | Add a picture to the library | `PHAssetCreationRequest.forAsset()` | `topo photos save PATH` |
| open | One photo's facts: where and when it was taken, its size, whether it is a Live Photo or a screenshot | `PHAsset.location`, `creationDate`, `mediaSubtypes` | `topo photos show ID` |
| open | A video's file, or a still from it | `PHImageManager.requestAVAsset(forVideo:…)`, `AVAssetImageGenerator` | `topo photos export ID --video` |
| open | The person picks photos, with no permission asked | `PHPickerViewController` (the composer's `+` uses it today) | `topo photos pick` |
| open | What was added since the last look | `PHPhotoLibrary.fetchPersistentChanges(since:)` | `topo photos changes` |
| ruling | Favourite, hide or edit a photo | `PHAssetChangeRequest` | `topo photos favorite ID` |
| ruling | Delete a photo | `PHAssetChangeRequest.deleteAssets(_:)` | `topo photos delete ID` |
| ruling | Make an album, or put photos in one | `PHAssetCollectionChangeRequest` | `topo photos album add …` |

### AlarmKit

`topo timer`, `Apps/Topo/Tools/TimerTool.swift:243`. The one kit issue 694 counts as mapped all the way. 8 of 8 rows mapped.

| State | Endpoint | Apple's call | `topo` form |
|---|---|---|---|
| mapped | A countdown that sounds at zero | `AlarmManager.schedule(id:configuration:)` with a countdown | `topo timer SPAN [LABEL]` |
| mapped | An alarm at a time, once or on named days | the same with `Alarm.Schedule` | `topo timer at TIME [LABEL] [--every DAYS]` |
| mapped | Topo's timers and alarms | `AlarmManager.alarms` | `topo timer list` |
| mapped | Pause and resume | `pause(id:)`, `resume(id:)` | `topo timer pause ID`, `topo timer resume ID` |
| mapped | Stop one sounding, start its next countdown, or take one off | `stop(id:)`, `countdown(id:)`, `cancel(id:)` | `topo timer stop ID`, `topo timer again ID`, `topo timer cancel ID` |
| mapped | The alert's words, buttons and the countdown's look | `AlarmPresentation`, `AlarmButton`, `AlarmAttributes` | `--title`, `--again`, `--button-text`, `--pause`, `--cancel`, and their text and icon options |
| mapped | A sound of the mind's own | `AlertConfiguration.AlertSound.named(_:)` | `--sound FILE` |
| mapped | A button, or the system's Stop, that hands Topo words as a turn | the alarm's `LiveActivityIntent`s | `--tell WORDS`, `--on-stop WORDS` |

### ActivityKit

`topo activity`, `Apps/Topo/Tools/ActivityTool.swift:18`. 4 of 5 rows mapped.

| State | Endpoint | Apple's call | `topo` form |
|---|---|---|---|
| mapped | The Live Activities running | `Activity.activities` | `topo activity` |
| mapped | Start one | `Activity.request(attributes:content:pushType:)` | `topo activity start SLOT JSON` |
| mapped | New content | `Activity.update(_:)` | `topo activity update ID JSON` |
| mapped | End one, and when it leaves the lock screen | `Activity.end(_:dismissalPolicy:)` | `topo activity end ID [--dismiss now\|default\|DATE] [JSON]` |
| open | Updates while Topo is suspended | push tokens, `pushToStartTokenUpdates` (issue 529) | no new form: the hub would send them |

### WidgetKit and RelevanceKit

`topo widget`, `topo control`, `Apps/Topo/Tools/WidgetTool.swift:32, ControlTool.swift:30`. The mind writes documents; the widget extension draws them. 4 of 5 rows mapped.

| State | Endpoint | Apple's call | `topo` form |
|---|---|---|---|
| mapped | What each home-screen and lock-screen widget shows, and its picture | `WidgetCenter.reloadTimelines(ofKind:)`, the timeline provider | `topo widget set SLOT JSON`, `topo widget image SLOT NAME PATH`, `topo widget clear [SLOT]` |
| mapped | Which slots are placed, and what was tapped | `WidgetCenter.getCurrentConfigurations(_:)` | `topo widget`, `topo widget taps [SLOT]` |
| mapped | When a widget is worth showing: a place, a time, sleep | `RelevantContext`, the document's `relevant` | the `relevant` field of `topo widget set` |
| mapped | Control Center and lock-screen controls: buttons and toggles | `ControlWidget`, `ControlCenter.reloadControls(ofKind:)` | `topo control set SLOT JSON`, `topo control state TOGGLE on\|off`, `topo control clear [SLOT]`, `topo control taps [SLOT]` |
| open | Widget updates while Topo is suspended | WidgetKit push notifications | no new form: the hub would send them |

### ReplayKit

`topo screen`, `Apps/Topo/Tools/ScreenTool.swift:71`. Only the person starts or stops a share. 2 of 3 rows mapped.

| State | Endpoint | Apple's call | `topo` form |
|---|---|---|---|
| mapped | Whether the screen is being shared, and how many stills are kept | `RPBroadcastSampleHandler` in the broadcast extension | `topo screen status` |
| mapped | The newest stills of the screen, into the guest's home | the same | `topo screen look [--last N]` |
| not for topo | Starting or stopping a share for the person | `RPSystemBroadcastPickerView` is theirs to press, by the tool's rule | none |

### OSLog

`topo log`, `Apps/Topo/Tools/LogTool.swift:41`. The app's own subsystem alone. 2 of 2 rows mapped.

| State | Endpoint | Apple's call | `topo` form |
|---|---|---|---|
| mapped | The app's own log lines, by time, category and text | `OSLogStore(scope: .currentProcessIdentifier)`, `getEntries(with:at:matching:)` | `topo log [--since MINUTES] [--category NAME] [--grep TEXT]`, `topo log --after CURSOR` |
| mapped | Each category's level | `TopoLog` | `topo log level [CATEGORY debug\|default\|off] [--for 30m]` |

### UIKit

`topo files`, `topo open-url`, `Apps/Topo/Tools/FilesTool.swift:60, OpenURLTool.swift:42`. The framework the app is drawn with; these are the parts that reach the device for the mind. 2 of 11 rows mapped.

| State | Endpoint | Apple's call | `topo` form |
|---|---|---|---|
| mapped | The person picks a file, copied into the memory | `UIDocumentPickerViewController` | `topo files pick [--into FOLDER]` |
| mapped | Claude's sign-in page, in the sign-in's sheet (with Authentication Services) | `ASWebAuthenticationSession` | `topo open-url URL` |
| open | Battery level, charging, low power mode, heat | `UIDevice.batteryLevel`, `batteryState`, `ProcessInfo.isLowPowerModeEnabled`, `thermalState` (`EnergyPulse` logs them today) | `topo device status` |
| open | The phone's model, system version, free space, time zone, language | `UIDevice`, `URLResourceValues.volumeAvailableCapacityForImportantUsage`, `Locale` | `topo device status` |
| open | Put text on the clipboard | `UIPasteboard.general.string` | `topo clipboard set TEXT` |
| open | Read the clipboard (the system shows its paste banner) | `UIPasteboard.general` | `topo clipboard` |
| open | The share sheet over a file from the guest's home | `UIActivityViewController` | `topo share PATH` |
| open | A tap the person feels | `UINotificationFeedbackGenerator`, `UIImpactFeedbackGenerator` | `topo haptic success\|warning\|error` |
| open | Screen brightness | `UIScreen.brightness` | `topo device brightness [VALUE]` |
| ruling | Open any web address or another app, which is also how a Shortcut is run by name | `UIApplication.open(_:options:completionHandler:)`: `topo open-url` opens Claude's sign-in hosts alone today | `topo open URL` |
| open | Print a file from the guest's home | `UIPrintInteractionController` | `topo print PATH` |

### MusicKit

`topo music`, `Apps/Topo/Tools/MusicTool.swift:61`. New with this change. Reads, and drives the Music app's own player; adds nothing to the library and changes no playlist. Needs the MusicKit service on the App ID and the Media & Apple Music permission; playing from the catalogue wants a subscription. 6 of 14 rows mapped.

| State | Endpoint | Apple's call | `topo` form |
|---|---|---|---|
| mapped here | What is playing in Music, whether it is playing and how far in | `SystemMusicPlayer.shared.queue.currentEntry`, `state.playbackStatus`, `playbackTime` | `topo music now` |
| mapped here | Play, pause, skip | `SystemMusicPlayer.play()`, `pause()`, `skipToNextEntry()`, `skipToPreviousEntry()` | `topo music play\|pause\|next\|previous` |
| mapped here | Search Apple Music's catalogue | `MusicCatalogSearchRequest` | `topo music search TERM [--kind song\|album\|artist\|playlist] [--limit N]` |
| mapped here | Play a song, an album or a playlist, from the library or the catalogue; an album or a playlist in order, with shuffle and the repeat of one song turned off | `MusicLibraryRequest`, `MusicCatalogResourceRequest`, `SystemMusicPlayer.shared.queue` | `topo music play song\|album\|playlist ID` |
| mapped here | The person's playlists, and what is on one | `MusicLibraryRequest<Playlist>`, `with([.tracks])` | `topo music playlists`, `topo music playlist ID` |
| mapped here | What they played lately | `MusicRecentlyPlayedRequest<Song>` | `topo music recent` |
| open | Search the person's own library | `MusicLibrarySearchRequest` | `topo music search TERM --library` |
| open | Queue something after what is playing, rather than in its place | `MusicPlayer.Queue.insert(_:position:)` | `topo music queue song\|album\|playlist ID [--next]` |
| open | Shuffle and repeat | `state.shuffleMode`, `state.repeatMode` | `topo music shuffle on\|off`, `topo music repeat off\|one\|all` |
| open | Apple Music's picks for the person, and the charts | `MusicPersonalRecommendationsRequest`, `MusicCatalogChartsRequest` | `topo music picks`, `topo music charts` |
| ruling | Add a catalogue song or album to the library | `MusicLibrary.shared.add(_:)` | `topo music add song\|album ID` |
| ruling | Make a playlist, or add a song to one | `MusicLibrary.shared.createPlaylist(name:…)`, `add(_:to:)` | `topo music playlist add …` |
| not for topo | Put an audio file into the library on the phone | MusicKit has no call for it: on iOS only a sync or the Music app on a Mac adds a file | none on the phone; see Scripting Bridge for the Mac |
| not for topo | Choose the speaker or the HomePod the sound comes out of | MusicKit has no call for it: the route is the person's to pick, in Control Center or `AVRoutePickerView` | none on the phone; see Scripting Bridge for the Mac |

### Notes and other scriptable apps, by Apple events

`topo notes`, `Apps/Shared/NotesTool.swift:62, :158`. New with this change, and the hub's alone: Apple gives no app a framework for Notes, on a phone or a Mac, so the Mac hub asks the Notes app by Apple events. It does not link Scripting Bridge; one fixed script sends the same events through `/usr/bin/osascript`. Read only. macOS asks the person once whether Topo Hub may control Notes. The names in Apple's column are the apps' scripting dictionaries'; Notes' were read off macOS 27.2, the other apps' were not. 4 of 11 rows mapped.

| State | Endpoint | Apple's call | `topo` form |
|---|---|---|---|
| mapped here | The notes, newest change first, in all folders or one | Notes: `notes` of each `folder`, their `name`, `id`, `modificationDate` | `topo notes [--folder NAME] [--limit N]` |
| mapped here | The notes whose title or text holds some words | Notes: `plaintext` of each note, compared by the script | `topo notes search TEXT [--limit N]` |
| mapped here | One note's text, with its folder and dates | Notes: `notes.byId(…)`, `plaintext`, `creationDate`, `passwordProtected` | `topo notes show ID` |
| mapped here | The folders and their accounts | Notes: `folders`, `container` | `topo notes folders` |
| open | What is attached to a note, by name | Notes: `attachments` of a note | `topo notes attachments ID` |
| open | The speakers and HomePods the Mac's Music app can play to, and which are on | Music: `AirPlay devices`, `selected` | `topo music speakers` on the hub |
| open | Play on a HomePod: choose the Mac's Music app's speakers | Music: `current AirPlay devices` | `topo music speakers set NAME…` on the hub |
| ruling | Make a note | Notes: `make new note` | `topo notes add TITLE --text TEXT` |
| ruling | Change, move or delete a note | Notes: `body`, `move`, `delete` | `topo notes edit ID …` |
| ruling | Put an audio file into the Music library on the Mac, which iCloud Music Library then carries to the phone | Music: `add` | `topo music import PATH` on the hub |
| not for topo | The text of a note locked with a password | Notes gives a script none | none |

## Kits a phone app can reach that `topo` does not

Each would be a new tool, so a new file under `Apps/Topo/Tools/`, a line in `ToolTable`, usually a usage string and often a capability on the App ID. None is written. The forms are proposals in the shape the existing tools have.

### HealthKit

Proposed as `topo health`, read only. Needs: the HealthKit capability on the App ID and Health's own sheet, one for every type at once. A refused read looks like no data, by Apple's design, so a tool can never say "denied".

| State | Endpoint | Apple's call | `topo` form |
|---|---|---|---|
| open | One measure over a span: a total where it adds up, an average with the low and the high where it does not, for 31 measures | `HKStatisticsQueryDescriptor` | `topo health read MEASURE [--from DATE] [--to DATE]` |
| open | The same for each hour, day, week or month of the span | `HKStatisticsCollectionQueryDescriptor` | `topo health read MEASURE … --by hour\|day\|week\|month` |
| open | A day at a glance: ten of the measures | `HKStatisticsQueryDescriptor`, once for each | `topo health day [DATE]` |
| open | The newest reading of a measure, when it was taken and what took it | `HKSampleQueryDescriptor`, newest first, one | `topo health latest MEASURE` |
| open | Sleep, each night by stage, for each source | `HKCategoryType(.sleepAnalysis)`, `HKSampleQueryDescriptor` | `topo health sleep [--from DATE] [--to DATE]` |
| open | Workouts: kind, length, distance, energy, average heart rate | `HKWorkout`, `HKSampleQueryDescriptor`, `statistics(for:)` | `topo health workouts [--from DATE] [--to DATE]` |
| open | Each sample of a measure in a span, one a line | `HKSampleQueryDescriptor` | `topo health samples MEASURE [--from DATE] [--to DATE]` |
| open | The activity rings | `HKActivitySummaryQueryDescriptor` | `topo health rings [--from DATE]` |
| open | The other category data: mindful minutes, cycle tracking, symptoms | `HKCategoryType`, `HKSampleQueryDescriptor` | `topo health read` for those types |
| open | What Health knows of the person: date of birth, sex, blood type | `dateOfBirthComponents()`, `biologicalSex()`, `bloodType()` | `topo health about` |
| open | Tell Topo when new data lands | `HKObserverQuery`, `enableBackgroundDelivery(for:frequency:)` | `topo health watch MEASURE --tell WORDS` |
| ruling | Write a sample: a weight, water, a mindful minute | `HKHealthStore.save(_:)` | `topo health add MEASURE VALUE` |
| ruling | Delete a sample Topo wrote | `HKHealthStore.delete(_:)` | `topo health delete ID` |
| gated | Clinical records | `HKClinicalType`: a separate capability and Apple's review | none |

### WorkoutKit

Proposed as `topo workout`. Needs: HealthKit's permission, and an Apple Watch to receive the plan.

| State | Endpoint | Apple's call | `topo` form |
|---|---|---|---|
| open | Put a planned workout on the Watch for a day | `WorkoutPlan`, `WorkoutScheduler.schedule(_:at:)` | `topo workout schedule JSON --on DATE` |
| open | The workouts scheduled | `WorkoutScheduler.scheduledWorkouts` | `topo workout list` |
| ruling | Remove a scheduled workout | `WorkoutScheduler.remove(_:at:)` | `topo workout remove ID` |

### Core Motion

Proposed as `topo motion`. Needs: The Motion and Fitness usage string and its permission.

| State | Endpoint | Apple's call | `topo` form |
|---|---|---|---|
| open | Steps, distance and floors over a span, with no Health permission | `CMPedometer.queryPedometerData(from:to:withHandler:)` | `topo motion steps [--from DATE] [--to DATE]` |
| open | What the person was doing: still, walking, running, cycling, driving | `CMMotionActivityManager.queryActivityStarting(from:to:to:withHandler:)` | `topo motion activity [--from DATE]` |
| open | Air pressure and height gained | `CMAltimeter` | `topo motion pressure` |
| open | How the phone is held right now | `CMMotionManager.deviceMotion` | `topo motion attitude` |
| open | Head movement from AirPods | `CMHeadphoneMotionManager` | `topo motion head` |

### WeatherKit

Proposed as `topo weather`. Needs: The WeatherKit capability on the App ID and Apple's attribution beside what is shown. Location only when no point is given.

| State | Endpoint | Apple's call | `topo` form |
|---|---|---|---|
| open | The weather now at a point | `WeatherService.weather(for:including: .current)` | `topo weather [--at LAT,LON]` |
| open | The next hours and days | `.hourly`, `.daily` | `topo weather --hourly`, `topo weather --daily` |
| open | Rain by the minute for the next hour | `.minute` | `topo weather --minute` |
| open | Severe weather alerts | `.alerts` | `topo weather alerts` |
| open | Sunrise, sunset and the moon | `SunEvents`, `MoonEvents` | `topo weather sun` |

### ShazamKit

Proposed as `topo music identify`. Needs: The ShazamKit service on the App ID and the microphone.

| State | Endpoint | Apple's call | `topo` form |
|---|---|---|---|
| open | Name the song playing in the room | `SHManagedSession.result()` | `topo music identify` |

### AVFoundation

Proposed as `topo camera`, `topo listen`. Needs: Topo links it for its voice already. The camera wants its usage string and Topo in front.

| State | Endpoint | Apple's call | `topo` form |
|---|---|---|---|
| open | A photo from the camera, into the guest's home | `AVCaptureSession`, `AVCapturePhotoOutput` | `topo camera snap [--front]` |
| open | A short recording of the room | `AVAudioRecorder`, on the session the voice already holds | `topo listen SPAN` |
| open | The torch | `AVCaptureDevice.setTorchModeOn(level:)` | `topo torch on\|off` |
| not for topo | Read text aloud in a system voice | `AVSpeechSynthesizer`: Topo has a voice of its own | none |

### Vision and VisionKit

Proposed as `topo see`. Needs: Nothing for a file already in the guest's home; the camera's usage string for a live scan.

| State | Endpoint | Apple's call | `topo` form |
|---|---|---|---|
| open | The text in a picture | `RecognizeTextRequest` | `topo see text PATH` |
| open | Barcodes and QR codes in a picture | `DetectBarcodesRequest` | `topo see codes PATH` |
| open | What a picture is of | `ClassifyImageRequest` | `topo see labels PATH` |
| open | The person scans paper with the camera | `VNDocumentCameraViewController` | `topo see scan` |
| open | Lift the subject out of a picture | `ImageAnalyzer`, `ImageAnalysisInteraction` | `topo see subject PATH` |

### Speech and Sound Analysis

Proposed as `topo hear`. Needs: Nothing for a file. Topo's own ear is Parakeet, not this.

| State | Endpoint | Apple's call | `topo` form |
|---|---|---|---|
| open | The words in a recording | `SpeechAnalyzer`, `SpeechTranscriber` | `topo hear words PATH` |
| open | What sounds are in a recording: a doorbell, a dog, an alarm | `SNAudioFileAnalyzer`, `SNClassifySoundRequest` | `topo hear sounds PATH` |

### Music Understanding and Media Intelligence

Proposed as `topo hear`, `topo see`. Needs: New in iOS 27; read from Apple's index only.

| State | Endpoint | Apple's call | `topo` form |
|---|---|---|---|
| open | A recording's tempo, key and structure | `MusicUnderstandingSession` | `topo hear music PATH` |
| open | A video's best moments and key frames | `VideoAnalyzer`, `KeyFrameAnalysisRequest` | `topo see moments PATH` |

### Foundation Models

Proposed as `topo local`. Needs: A phone with Apple Intelligence on.

| State | Endpoint | Apple's call | `topo` form |
|---|---|---|---|
| open | Ask the on-device model, with no network | `LanguageModelSession.respond(to:)` | `topo local ask PROMPT` |
| open | Whether it is there | `SystemLanguageModel.default.availability` | `topo local status` |

### Translation

Proposed as `topo translate`. Needs: The language packs downloaded; a session wants a view to hang from.

| State | Endpoint | Apple's call | `topo` form |
|---|---|---|---|
| open | Translate text on the phone, with no network | `TranslationSession.translate(_:)` | `topo translate TEXT --to LANGUAGE` |
| open | Which language pairs are ready | `LanguageAvailability.status(from:to:)` | `topo translate languages` |

### Image Playground

Proposed as `topo image`. Needs: A phone with Apple Intelligence on.

| State | Endpoint | Apple's call | `topo` form |
|---|---|---|---|
| open | Make a picture from a description, into the guest's home | `ImageCreator.images(for:style:limit:)` | `topo image create PROMPT [--style NAME]` |

### Core Spotlight

Proposed as `topo spotlight`. Needs: Nothing. It reaches Topo's own index alone, never other apps' content.

| State | Endpoint | Apple's call | `topo` form |
|---|---|---|---|
| open | Put something of Topo's in the phone's search: a note, a past turn | `CSSearchableIndex.indexSearchableItems(_:)` | `topo spotlight add ID TITLE [TEXT]` |
| open | Take it out | `deleteSearchableItems(withIdentifiers:)` | `topo spotlight remove ID` |

### Quick Look

Proposed as `topo show`. Needs: Topo in front.

| State | Endpoint | Apple's call | `topo` form |
|---|---|---|---|
| open | Show the person a file from the guest's home: a PDF, a picture, a sheet | `QLPreviewController` | `topo show PATH` |

### WebKit and Safari Services

Proposed as `topo web`. Needs: A design of its own: `topo open-url` opens Claude's sign-in hosts alone today, and a page the mind drives is the widest hole the tool service would have.

| State | Endpoint | Apple's call | `topo` form |
|---|---|---|---|
| ruling | A web page inside Topo that the mind reads and drives and the person can take over | `WKWebView`, `evaluateJavaScript(_:)`, `takeSnapshot(with:completionHandler:)` | `topo web open URL`, `topo web read`, `topo web tap …`, `topo web snapshot` |
| ruling | A web page shown to the person in Safari's sheet | `SFSafariViewController` | `topo web show URL` |

### Message UI

Proposed as `topo compose`. Needs: Topo in front. The person presses Send; nothing goes without them.

| State | Endpoint | Apple's call | `topo` form |
|---|---|---|---|
| ruling | A text message written for the person to send | `MFMessageComposeViewController` | `topo compose message --to NUMBER --body TEXT` |
| ruling | An email written for the person to send | `MFMailComposeViewController` | `topo compose mail --to ADDRESS --subject TEXT --body TEXT` |

### Local Authentication

Proposed as `topo confirm`. Needs: The Face ID usage string.

| State | Endpoint | Apple's call | `topo` form |
|---|---|---|---|
| open | Have the person prove it is them before something sensitive | `LAContext.evaluatePolicy(_:localizedReason:)` | `topo confirm REASON` |

### Core Haptics

Proposed as `topo haptic`. Needs: Topo in front.

| State | Endpoint | Apple's call | `topo` form |
|---|---|---|---|
| open | A pattern the person feels | `CHHapticEngine`, `CHHapticPattern` | `topo haptic play PATTERN` |

### Core NFC

Proposed as `topo nfc`. Needs: The NFC capability, its usage string, Topo in front and the system's scan sheet.

| State | Endpoint | Apple's call | `topo` form |
|---|---|---|---|
| open | Read a tag the person holds the phone to | `NFCNDEFReaderSession` | `topo nfc read` |
| ruling | Write a tag | `NFCNDEFTag.writeNDEF(_:)` | `topo nfc write TEXT` |

### Core Bluetooth

Proposed as `topo bluetooth`. Needs: The Bluetooth usage string and its permission.

| State | Endpoint | Apple's call | `topo` form |
|---|---|---|---|
| open | The Bluetooth LE devices nearby | `CBCentralManager.scanForPeripherals(withServices:)` | `topo bluetooth scan` |
| open | Read a value from one | `CBPeripheral.readValue(for:)` | `topo bluetooth read DEVICE CHARACTERISTIC` |
| ruling | Write a value to one | `CBPeripheral.writeValue(_:for:type:)` | `topo bluetooth write DEVICE CHARACTERISTIC VALUE` |

### Network Extension

Proposed as `topo wifi`. Needs: The Access Wi-Fi Information and Hotspot Configuration entitlements; the rest of the kit (VPNs, filters) is for another kind of app.

| State | Endpoint | Apple's call | `topo` form |
|---|---|---|---|
| open | The Wi-Fi network the phone is on | `NEHotspotNetwork.fetchCurrent()` (also wants Location) | `topo wifi` |
| ruling | Join a network the person names | `NEHotspotConfigurationManager.apply(_:)` | `topo wifi join NAME` |

### Journaling Suggestions

Proposed as `topo journal`. Needs: The `com.apple.developer.journal.allow` entitlement, an iPhone, Topo in front.

| State | Endpoint | Apple's call | `topo` form |
|---|---|---|---|
| open | The person picks one of the moments the system suggests: a walk, a place, photos | `JournalingSuggestionsPicker` | `topo journal pick` |

### EnergyKit

Proposed as `topo energy`. Needs: The EnergyKit entitlement; where Apple has grid data.

| State | Endpoint | Apple's call | `topo` form |
|---|---|---|---|
| open | When electricity at home is cleaner or cheaper over the next day | `ElectricityGuidance` | `topo energy guidance` |

### PassKit and FinanceKit

Proposed as `topo wallet`. Needs: Money. Paying is not for `topo` at all; the reads are gated by Apple.

| State | Endpoint | Apple's call | `topo` form |
|---|---|---|---|
| gated | The passes in Wallet | `PKPassLibrary.passes()`: only passes of Topo's own pass type | none |
| ruling | Offer a pass file for the person to add to Wallet | `PKAddPassesViewController` | `topo wallet add PATH` |
| gated | Apple Card, Cash and Savings balances and transactions | `FinanceStore.transactions(query:)`: an entitlement Apple grants | `topo wallet transactions` |
| not for topo | Pay for something | `PKPaymentAuthorizationController` | none |

### Family Controls, Device Activity and Managed Settings

Proposed as `topo focus`. Needs: The Family Controls entitlement, which Apple grants on request for distribution.

| State | Endpoint | Apple's call | `topo` form |
|---|---|---|---|
| gated | Hold apps the person picks behind a shield for a while | `FamilyActivityPicker`, `ManagedSettingsStore.shield` | `topo focus shield --for SPAN` |
| gated | Tell Topo when a usage limit is reached | `DeviceActivityCenter.startMonitoring(_:during:events:)` | `topo focus watch …` |
| not for topo | How long the person spent in each app | the report is drawn in a sandboxed extension and cannot leave it | none |

## Kits Topo uses for its own running

Linked and used, and not something the mind calls for the person. No endpoint is proposed.

| Technology | Where |
|---|---|
| CloudKit | the log, the lease, the surfaces: `Packages/TopoCore` |
| Background Tasks | a turn's continued processing: `Apps/Topo/ContinuedTurn.swift` |
| Background Assets | the voice's model pack: `Apps/Client/BundleStore.swift` |
| StoreKit | beside the asset pack: `Apps/Assets/TopoAssets.swift`; buying anything is not for `topo` |
| MetricKit | energy diagnostics: `Apps/Topo/EnergyPulse.swift` |
| Apple CryptoKit | hashes and keys across the packages |
| Security | the keychain, for connections' tokens |
| Network | sockets, the lease probe, the tool service's listener |
| dnssd | the guest's DNS forwarder |
| Authentication Services | the sign-in sheet: `Apps/Shared/WebAuth.swift` |
| AVFAudio | the audio session, the ear and the voice; `topo voice` sets Topo's own settings over it |
| Core ML | the end-of-turn model: `Apps/Client/SmartTurn.swift` |
| App Intents | the Shortcuts actions, the widgets' and controls' intents, the alarm's buttons: the system calling Topo, not the mind calling the system |
| CallKit | `CXCallObserver` alone, to know a call is on: `Apps/Topo/TopoApp.swift:272`. Topo places no call, by rule |
| os | the app's logging, which `topo log` reads back through OSLog |
| AppKit | the hub's menu-bar app |
| Service Management | the hub's launch agent: `Apps/TopoHub/HubKeeping.swift` |

## Not a `topo` endpoint

The remaining 334, by the reason each is out. A kit is named once in this document, so these lists with the three sections above are all 399.

### The interface half, or an older or lower form, of a kit already in the map (14)

Their endpoints are counted under the kit named.

Contacts UI, Core Location UI, EventKit UI, FinanceKitUI, GeoToolbox, Local Authentication Embedded UI, Managed Settings UI, Matter, MatterSupport, Media Player, Screen Time, ScreenCaptureKit, SiriKit, User Notifications UI.

### Work the guest or the mind already does itself (9)

No person's data and no device behind them: Alpine's own tools or the model do the same job.

Apple Archive, Compression, DataDetection, JavaScriptCore, Link Presentation, Natural Language, PDFKit, Quick Look Thumbnailing, Tabular Data.

### Draws or drives an app's own screens (21)

What Topo is built with, or would be; nothing the mind calls.

Accessibility, Apple Pencil, ARKit, AVKit, Core Animation, Core Text, CoreAudioKit, GameplayKit, Media Accessibility, Now Playing, PaperKit, PencilKit, RealityKit, RoomPlan, SceneKit, SpriteKit, Swift Charts, SwiftUI, Symbols, TipKit, WatchKit.

### Language, runtime and data building blocks (18)

Bundle Resources, Combine, Core Data, Core Foundation, Core Transferable, Dispatch, Distributed, ExtensionFoundation, ExtensionKit, Foundation, Objective-C Runtime, Observation, RegexBuilder, Swift, SwiftData, Synchronization, System, Uniform Type Identifiers.

### Low-level graphics, audio, media, machine-learning and system plumbing (44)

Some are linked by Topo (Accelerate, Image I/O, Core Image, Audio Toolbox); none is something to do for a person.

Accelerate, Audio Toolbox, Audio Unit, CFNetwork, Cinematic, ColorSync, Compute Graph, Core AI, Core Audio, Core Audio Types, Core Graphics, Core Image, Core Media, Core Services, Core Telephony, Core Video, Create ML, Create ML Components, Darwin Notify, DeviceCheck, GSS, hvf, Image I/O, IOKit, IOSurface, LightweightCodeRequirements, Media Toolbox, Metal, Metal Performance Shaders, Metal Performance Shaders Graph, MetalFX, MetalKit, ML Compute, Model I/O, Multipeer Connectivity, PHASE, simd, Spatial, System Configuration, USDKit, Video Toolbox, Watch Connectivity, WirelessInsights, XPC.

### Telephone calls and carrier messaging (5)

Topo places no call: a `CXProvider`, a `CXStartCallAction` or a `voip` mode anywhere in the product is a defect (`CLAUDE.md`, *Audio lifecycle*).

LiveCommunicationKit, Push to Talk, PushKit, SMS and Call Reporting, TelephonyMessagingKit.

### Extension points and surfaces for another kind of app (73)

Browsers, marketplaces, device management, classrooms, games, ads, media services, identity and payment terminals, and makers of accessories.

Accessory Live Activities, Accessory Notifications, Accessory Transport Extension, AccessorySetupKit, Account Data Transfer, AdAttributionKit, AdServices, AdSupport, App Clips, App Data Transfer, App Tracking Transparency, AppMigrationKit, Assignables, AudioAccessoryKit, Automated Device Enrollment, Automatic Assessment Configuration, AVRouting, AVSystemRouting, BrowserEngineCore, BrowserEngineKit, BrowserKit, CareKit, CarKey, CarPlay, ClassKit, ClassKit UI, ContactProvider, Core MIDI, CryptoTokenKit, Declared Age Range, DeviceDiscoveryExtension, DeviceDiscoveryUI, DockKit, Exposure Notification, External Accessory, File Provider, File Provider UI, Game Controller, GameKit, GameSave, Group Activities, HomeExtensions, IdentityDocumentServices, IdentityDocumentServicesUI, ImageCaptureCore, LockedCameraCapture, Managed App Distribution, ManagedApp, MarketplaceKit, Media Device, Media Intents, Media Setup, Messages, Nearby Interaction, PermissionKit, ProximityReader, ResearchKit, Safari app extensions, SafetyKit, SecureElementCredential, Sensitive Content Analysis, SensorKit, ServicesAccountLinking, Shared with You, Suggested Actions, Thread Network, Touch Controller, TranslationUIProvider, Trust Insights, Video Subscriber Account, Visual Intelligence, Wi-Fi Aware, Wi-Fi Infrastructure.

### Server-side and web APIs, feeds and file formats (45)

Called from a server or a web page, not from the phone.

Account & Organizational Data Sharing, Advanced Commerce API, App License Delivery SDK, App Store Connect API, App Store Receipts, App Store Server API, App Store Server Notifications, Apple Ads, Apple Ads Platform API, Apple Maps Server API, Apple Music API, Apple Music Feed, Apple News, Apple Pay Merchant Token Management API, Apple Pay Merchant Token Usage Information API, Apple Pay on the Web, Apple Pay Web Merchant Registration API, Apple School Manager and Apple Business APIs, Apple TV Feed, Automatic Sign-In API, CKTool JS, ClassKit Catalog API, CloudKit JS, Creator Studio Document Exporting API, Device Management, External Purchase Server API, HTTP Live Streaming, Keynote Interchange Format, LivePhotosKit JS, MapKit JS, Maps Web Snapshots, MusicKitJS, Notary API, QuickTime File Format, Retention Messaging API, Roster API, Sign in with Apple, Siri Event Suggestions Markup, SiriKit Cloud Media, SKAdNetwork for Web Ads, USD, Wallet Orders, Wallet Passes, WeatherKit REST API, WebKit JS.

### Other platforms only (64)

macOS, tvOS, visionOS or watchOS alone. The hub's mind runs on a Mac with a shell of its own and reaches the Mac's kits without `topo`.

Accessory Access, Application Services, AudioDriverKit, BlockStorageDeviceDriverKit, Collaboration, Compositor Services, Core HID, Core Media I/O, Core WLAN, Disk Arbitration, DiskImageKit, DriverKit, Endpoint Security, Exception Handling, Execution Policy, Finder Sync, Force Feedback, Foveated Streaming, FSKit, HIDDriverKit, Hypervisor, Immersive Media Support, InputMethodKit, IOBluetooth, IOBluetooth UI, IOUSBHost, iTunes Library, Kernel, Latent Semantic Mapping, Mac Catalyst, MailKit, Media Library, MediaExtension, MIDIDriverKit, NetworkingDriverKit, Open Directory, Paravirtualized Graphics, PCIDriverKit, Preference Panes, Professional Video Applications, Quartz, QuickLook UI, Screen Saver, SCSIControllerDriverKit, SCSIPeripheralsDriverKit, Security Foundation, Security Interface, SerialDriverKit, Spatial Preview, System Extensions, TabletopKit, TV Services, TVML, TVMLKit, TVMLKit JS, TVUIKit, USBDriverKit, USBSerialDriverKit, VideoDriverKit, Virtualization, VisionEntitlementServices, visionOS, vmnet, watchOS apps.

### Developer tools, testing and documentation (31)

Analytics Reports, App Intents Testing, Apple silicon, Automator, CrashReportExtension, Developer Tools Support, DocC, Enterprise Program API, Evaluations, Installer JS, PackageDescription, Playground Bluetooth, Playground Support, Private Cloud Compute Security Guide, Reality Composer Pro, Safari Developer Features, ShaderGraph, Siri Evaluations, StateReporting, StoreKit Test, Swift packages, Swift Playgrounds, Swift Testing, Technotes, Updates, Xcode, Xcode Cloud, XcodeKit, xcselect, XCTest, XCUIAutomation.

### Deprecated or replaced (10)

Accounts, Address Book, Address Book UI, Assets Library, ClockKit, GLKit, iAd, Notification Center, OpenGL ES, Social.

## What decides the rest

- **The 53 open rows in kits already reached** are additions to tools that exist, most of them reads behind a permission the tool already asks. They are the cheapest next step: no new capability, no new usage string except where the row says so.
- **The 32 ruling rows** are one question asked 32 times: may the mind change or delete what the person already has, send something in their name, or open a page. Today `topo` adds an event, a reminder and a photo, marks a reminder done, and edits and deletes nothing. A plan that names which of these it may do, and what the person sees first, decides them together.
- **The candidate kits** each cost a capability or a usage string, and a usage string the built product lacks ends the process at the call (`CLAUDE.md`, *The tool service*). WeatherKit and Core Motion are the two with the most a person would ask for.
- **`RemoteCallRunner.allowed`** names the tools a hub may run on the phone, and a widget's control may run any of the phone's tools, those in `WidgetAction.unlockTools` only once the phone is unlocked. A new subcommand of a tool is reachable from a widget the day it lands, and from the hub where its tool is on that list, so each new form is judged against both. `topo music` is not on the hub's list: a hub's mind does not drive the phone's Music through `topo --device`, which is a ruling to make and not an oversight. `topo notes` is the hub's own and is reached by neither.

## Method

The index and each technology's page were fetched from Apple's documentation JSON (394 of the 399 have a page; CareKit, ResearchKit, DocC, MusicKitJS and the Private Cloud Compute Security Guide are links out). Platform availability is Apple's metadata. The tools' forms are their own usage text, and the calls named for a mapped row are the ones in the file cited. The calls named for an open row were not compiled against an SDK: they are the names in Apple's documentation, and the kits new in iOS 27 (Music Understanding, Media Intelligence) are named from the index alone.

# Take One

A native iPhone teleprompter, recorder, and multi-clip video editor for iOS 17 and later. Scripts and projects save locally. Supabase can store private versions of current projects and finished exports. On-device speech recognition powers voice-follow and transcription. Optional OpenAI and Anthropic integrations provide writing and editing assistance.

## Run on an iPhone

1. Open `TakeOne.xcodeproj` in Xcode 16.3 or later on a Mac.
2. Select the TakeOne target. Under **Signing & Capabilities**, select your Apple development team. Use a unique bundle identifier if Xcode requests one.
3. Select your connected iPhone as the run destination and press **Run**. Allow camera and microphone access to record.

The project includes a shared scheme, app icon, permission descriptions, and privacy manifest. It has no third-party package dependencies.

## Record a take

Open **Scripts** to write, edit, paste, copy, or duplicate a script. **Rehearse** opens a reader with an adjustable words-per-minute pace. **Use in studio** loads the script on the camera. The Studio text-size button controls size, speed, mirror mode, visibility, and background shade. Drag the script to reposition it.

In **Studio**, turn the phone before starting a take. Tap the resolution control to choose 1080p or 4K at 30 fps. Each lens is checked for the selected format. Tap the image to focus, or use manual lens position on cameras that support it. **Portrait blur** uses person segmentation to soften the background. Its result depends on the subject and scene. Cameras that support a simultaneous effects monitor show the look while filming.

Press the red button to record. The prompter scrolls after the countdown. You can pause or rewind the script independently of recording. Stopping opens the take in the editor. The source movie retains its original image so the look, blur, crop, and text remain editable.

## Edit and export

The editor opens in portrait, with the preview above the timeline. The canvas and export aspect ratios are independent of the phone orientation.

- Add clips with the **+** at the end of the timeline. Choose a segment from an existing cut or import a video from Photos. Use the clip menu to reorder, duplicate, or remove it.
- Select a clip and scrub the playhead to **Split** it. **Trim** sets in and out points and playback speed.
- **Tap the join between two thumbnails** to choose **Cut**, **Dissolve**, **Dip to black**, or **Wipe**. Set the duration and tap **Apply & play** to watch the edit. The editor caps overlap at half the length of either neighboring clip and fades source audio across the overlap.
- **Look** provides six treatments, exposure, and portrait blur. **Text** adds a caption for the selected segment. **Canvas** changes project aspect ratio and resolution, with zoom and horizontal or vertical reframing for the selected clip.
- **Audio** controls the clip level and adds a separately mixed soundtrack from Files. Undo and redo operate within the editing session. Applied edits save automatically.
- **Export → Render video** creates a 30 fps MP4. Choose **Share video** for available iOS share extensions, or **Save to Photos** and select the video in Facebook, Instagram, or TikTok. The destination app handles the final post. App availability and supported sharing actions vary by installed version.

## Subtitles and transcript editing

In the editor, tap **Subtitles** and choose **Transcribe clip on device**, or add a cue at the playhead. Tap a phrase to correct its wording and start or end time. Choose Modern, Rounded, Editorial, or Mono, pick a text color, and adjust the size and vertical placement for that clip. Safe-area guides approximate social app controls. Timed subtitles are rendered into exported movies.

The phrase menu lets you cut the corresponding footage or record the line again. Preview the change in context, then choose **Keep edit** or **Discard**. Gaps between phrases have a **Shorten pause** action. Applied edits support undo.

Turn on **Follow my voice** in the prompter or rehearsal controls. Apple Speech uses the device language and requires on-device recognition support. Camera formats that can supply a microphone sample stream support voice-follow while filming.

Under **Canvas**, choose a format and use **Track face for this format** to sample faces across the clip. The crop follows interpolated positions. Zoom and offsets are saved per clip and format. Select multiple aspect ratios in **Export** to render them together.

## AI writing, edits, and hashtags

Open **AI → AI settings** in the editor, choose OpenAI or Anthropic, and enter your API key. Each provider has its own Keychain entry and editable model ID. The settings screen lets you replace or remove a key. Requests use the provider’s API billing.

**Generate copy & edit suggestions** uses the visible clip content, visual labels, and the creative brief. The app can transcribe missing speech on device. Review the post and hashtags, then select any proposed trims, speed changes, or looks. **Apply** saves your choices. **Suggest hashtags on device** also works without an API key. The export sheet includes a copy button for social apps that ignore text passed with a video.

In the script editor, **Write** drafts or rewrites a script. Review the result before choosing **Use this draft** and saving the script.

API credentials are stored in the device-only Keychain. The selected provider receives text when you request generation. Video frames and microphone audio are processed on the iPhone. Review your provider account’s retention and billing settings.

## Supabase project storage

Enable email/password authentication in your Supabase project. From this repository, run `supabase link --project-ref rslnwzfzokayojnzilkj` and `supabase db push` to install the migration. For local development, `supabase start` applies it to the local stack. The migration creates the private `takeone-media` bucket and the `takeone_versions` table. Set the hosted Storage file-size limit to accommodate your longest recordings within your plan allowance.

On your iPhone, open **Cuts → Cloud projects** (the cloud icon). The TakeOne project URL is prefilled. You can also prefill its publishable key for distribution with the Xcode build setting `SUPABASE_PUBLISHABLE_KEY`. Otherwise enter the publishable key, then sign in or create an account. If email confirmation is enabled, confirm the email and sign in. A second iPhone can access the same versions using the same project and account.

- **Current projects.** In Cuts, open a project's menu and choose **Save draft to cloud**. Each save creates a version containing the edit decisions, source clips, and soundtrack. Editing continues to autosave locally between cloud saves.
- **Finished projects.** In Export, render the selected formats, then choose **Save finished project to cloud**. This saves the editable project and the selected MP4s together.
- **Recovery.** In **Cloud projects**, tap a version and choose **Restore editable copy** to add it to Cuts. For a finished version, **Download and share MP4** retrieves the original renders.

Cloud saves are explicit and versioned. Repeated clips reuse the same private media object within the account. A version appears after all its uploads succeed. The app checks downloaded file hashes before restoring the edit. Supabase row-level security restricts versions and media to their owner. Session credentials use the device-only Keychain.

## Verification

Run the repeatable audit from the project directory.

```sh
Checks/audit.sh
```

It exercises provider request and response contracts with synthetic credentials, subtitle timing, retakes, transcript edits, voice matching, stored projects, format-specific framing, and 1,500 generated multi-clip timelines. It checks the project and manifests. On a Mac with Xcode it also builds the Release configuration for iOS Simulator. With Gitleaks installed it scans the working tree.

With a local Supabase stack running, `Checks/cloud.sh` exercises real account isolation, multi-chunk media transfers and project restores through the app’s networking code. It creates two disposable accounts in the local stack.

For the media integration check, boot an iOS 17 or newer simulator in Xcode and run the following command. It generates two source movies, renders each transition, and checks exported dimensions, frame rate, duration, subtitle timing and color, and transition pixels. You can pass a simulator UDID to select a specific device.

```sh
Checks/render-on-simulator.sh
```

Before distribution, verify live recording, microphone routing, speech-model availability, provider access with your own keys, and social share destinations on an iPhone.

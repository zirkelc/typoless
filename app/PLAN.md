# Typoless

macOS menu bar app that fixes grammar, spelling, punctuation and casing in any text field,
triggered by a global shortcut. Corrects only. Never rephrases, never rewrites.

Bundle ID: `dev.zirkelc.typoless`
App Group (reserved): `group.dev.zirkelc.typoless`

## Scope decisions

| Question | Decision |
|---|---|
| Languages | English + German |
| Hardware | Apple Silicon only |
| Trigger | Double-⌘ **and** a conventional configurable hotkey, both shipped |
| Scope when nothing selected | Whole field |
| Distribution | Developer ID, notarized, direct download. The Mac App Store is not achievable; see below |
| Spellchecker pre-pass | Skipped. The target is non-obvious issues (missing commas, casing), which `NSSpellChecker` does not catch anyway |

## Tech stack

| Layer | Choice | Why |
|---|---|---|
| Language / UI | Swift 6 (strict concurrency) + SwiftUI views inside AppKit windows, `NSStatusItem`, `LSUIElement=1` | Needs AXUIElement, global event monitoring, borderless overlay windows, low latency, small RSS. A cross-platform shell would need a native helper for all of it anyway. |
| LLM | **Foundation Models** (`@Generable` guided generation, streaming) | On-device, no model download, Apple manages lifecycle and memory, covers en + de, free, sandbox-safe, no entitlement. |
| Corrector abstraction | `Corrector` protocol | Two backends, chosen in the menu. The pipeline is indifferent to which is behind it. |
| Second backend | MLX via `ml-explore/mlx-swift-lm` (`MLXLLM`, `MLXLMCommon`, `MLXHuggingFace`) | Downloadable models for comparison against Apple's. Needs `huggingface/swift-huggingface` and `huggingface/swift-transformers` added separately: `MLXHuggingFace` is macro-only and expands into code the consumer must supply the hub client and tokenizer for. |
| Text I/O | Accessibility API (`AXUIElement`), clipboard-paste fallback | AX gives selection ranges, minimal in-place edits and preserves rich text. Paste is the universal fallback. |
| Double-⌘ trigger | `NSEvent.addGlobalMonitorForEvents(matching: [.flagsChanged, .keyDown, .leftMouseDown])` | Passive observation. Double-⌘ never needs to be consumed, so no `CGEventTap`: no Input Monitoring grant, no MAS review risk, no `kCGEventTapDisabledByTimeout` class of bugs. |
| Conventional hotkey | Carbon `RegisterEventHotKey` directly | Needs no permission, and consumes the keystroke, which passive monitoring cannot. No dependency yet; `sindresorhus/KeyboardShortcuts` wraps the same call and is worth adopting when settings need a recorder UI. |
| Language detection | `NLLanguageRecognizer`, constrained to `{en, de}` | Free, instant, on-device. Runs per paragraph because en/de code-switching within one field is expected. |
| Launch at login | `SMAppService` | Sandbox-safe. |
| Updates | Sparkle | No store to handle updates for us. |

## Core pipeline

1. Trigger fires. Capture frontmost app and `kAXFocusedUIElement`.
2. Read `kAXSelectedText`. If empty, read `kAXValue` (whole field). Record `kAXSelectedTextRange` and caret offset.
3. Bail-outs: secure text field, `IsSecureEventInputEnabled()`, denied app, empty text, over the length cap.
4. Detect language per paragraph. Mask spans that must never change: URLs, emails, `@mentions`, `#channels`, inline code, fenced code blocks, emoji.
5. Split on paragraph boundaries to fit the model context. Correct each chunk independently with a short language header.
6. Model returns **only the corrected text**. The edits are derived here by comparing it against the original, never reported by the model.
7. **Guardrail pass.** Reject any change that is not spacing, punctuation, capitalisation or an in-place spelling fix; that touches a protected span; or that would leave a chunk with more changes refused than accepted, in which case the whole chunk is dropped.
8. Write each surviving edit as **its own range replacement, back-to-front**, so text the correction did not touch is never rewritten. Falls back to whole value, then paste, only for fields that refuse in-place edits. Every write is confirmed by reading the value back.
9. Restore caret to the original offset adjusted by the net delta of the changes before it.

Steps 6-7 are the product. The "don't rephrase" constraint cannot be enforced by prompting alone; the
deterministic guardrail is what enforces it. Step 8 is equally non-negotiable: replacing a whole
Electron composer with a plain string destroys mentions, links and formatting.

## Permissions

Two gates, neither grantable programmatically.

1. **Accessibility** (`AXIsProcessTrustedWithOptions`) — read/write text in other apps, observe modifier keys.
2. **Apple Intelligence enabled** — not TCC. Check `SystemLanguageModel.default.availability`; hard gate in v1.
3. **Input Monitoring** (`CGPreflightListenEventAccess`, `CGRequestListenEventAccess`) — only for Quick Fix, and asked for when the user turns Quick Fix on, not during setup. A global `NSEvent` keyDown monitor and an event tap both see no key presses without it. macOS applies a new grant only after the app is quit and opened again, and System Settings offers that itself.

An app that has never called `AXIsProcessTrustedWithOptions` with the prompt
option does not appear in the accessibility list in System Settings at all, so
the user goes looking for a row that does not exist. The setup window therefore
prompts once as soon as it appears, rather than waiting for a button press.

Onboarding window: one checklist, each row is title + one-line why + live status dot + **Grant** button
deep-linking to `x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility`.
Poll status every second so rows flip to green without a restart. Final step is a live text field inside
our own window that runs the full pipeline, so the user verifies before touching Slack. Re-shown
automatically if a permission is later revoked.

## Menu bar

Icon states: idle (the logo mark) / working / paused / needs-attention / downloading.
Menu: status and the trigger to press, Undo, History…, Pause, Models ▸, Settings…,
Set Up…, About, Quit. No "Fix Now": the trigger does that from the app being typed
in, and menu key equivalents only work while the menu is open.

## Settings

- **General** — launch at login, double-⌘ on/off, conventional hotkey recorder, revert shortcut, show icon.
- **Models** — every model, its size, whether it is on disk, a download button, and which one is the default.
- **Languages** — the languages added, with an Add menu, and a per-language model override.
- **Corrections** — a table of rules per added language (each shown with an example in that language), and how long a correction stays undoable in history. Whether the guardrail applies is not a setting: it always does, and the switch that used to say so is now a debug-build item.
- **Sentence-final punctuation** — whether a message with no closing mark gets one. A per-language rule, enforced in the guardrail rather than asked of the model, which does not work: the eval variant that named terminal punctuation made Gemma start deleting full stops from text that was already correct. It was briefly a per-app override too, and that was removed: singling out one rule because it is the noisiest is a reason to fix the rule, and it made the effective rule set depend on which window was in front in a way nothing in the UI showed.
- **Quick Fix** — a switch (off by default) and a table of the user's typos with their fixes, edited in a popup. See "Quick Fix" below.
- **Apps** — deny-list, plus per-app overrides for the settings above. Default-denied: terminals, Xcode, VS Code, password managers.
- **Privacy** — "nothing leaves your Mac", opt-in local log. The one exception is a bug report, which the user reads and submits themselves from the history window. It is a prefilled issue on the public tracker, `zirkelc/typoless`, and the app asks before opening the browser, every time and with no way to switch the question off: the report carries the user's own writing into a page anyone can read.

## Overlay animation

Borderless, non-activating, click-through `NSWindow` at `.screenSaver` level over the target field.
Because there is no pre-pass, every invocation pays a full model round-trip (~1-3s), so this is
load-bearing feedback, not decoration.

Three tiers, chosen per correction, best answer first:

1. Per visual line. `kAXLineForIndexParameterizedAttribute` and
   `kAXRangeForLineParameterizedAttribute` give the range of each line, clipped
   to what is being corrected and trimmed of its line break (a rect drawn over a
   line break stretches to the far edge of the field). Each line range is then
   passed to `kAXBoundsForRangeParameterizedAttribute`. Capped at 40 lines,
   since every line costs a round trip to the other app.
2. One rect for the whole range, where the per-line attributes are missing.
3. The element's own frame.

Tiers 1 and 2 are used only when every rect they produce sits inside the field's
own frame. Text scrolled out of view reports rects outside the field or clamped
to its edge, and an animation drawn there points at nothing. If the field's frame
is unknown there is no way to tell a good trace from a bad one, so tier 3 wins by
default. **Falling back to the whole field is the correct outcome, not a
degraded one.**

Measured: `com.t3tools.t3code` (Electron) implements neither the per-line
attributes nor `AXBoundsForRange`, so it always lands on tier 3. Native
`NSTextView` apps (TextEdit, Notes, Mail, Messages) implement all three.

The sweep runs on a single phase spanning the whole block rather than per line,
so wrapped text reads as one pass over the passage instead of several lines
blinking independently.

The overlay hides as soon as the user activates another app. It is drawn at a
fixed place over a specific field, and because the panel floats above everything
and joins every space, leaving it up means an amber bar sitting over unrelated
windows until the correction finishes.

The same switch also **abandons the correction**, and that part is a safety
matter rather than tidiness. Pasting is aimed at whichever app is frontmost, not
at a particular element, so a correction that finishes after the user has moved
on would select all and paste into whatever they switched to, over whatever they
had selected there. The target records the owning process and the write is
skipped unless that app is still frontmost. Slow backends widen this window from
a fraction of a second to several, so it is not a rare case.

## Risks

1. **Rich text.** Whole-field plain-string replacement destroys mentions, links, emoji. Closed at M3 by step 8: only the changed words are written, so the characters carrying formatting are never touched. Still live for fields that refuse in-place edits and fall through to paste, which is Electron in practice.
2. **Whole-field scope + no pre-pass.** A stray double-⌘ in a long composer rewrites everything the user typed. Revert Last Fix is the safety net, and minimal writes shrink the blast radius to the words that actually changed.
3. **Double-⌘ false positives** during ⌘-Tab, plus ~250-300ms of forced latency before we know it was not a triple tap. Require no other key or mouse event between taps. The conventional hotkey is the escape hatch.
4. **Secure input** blocks event monitoring system-wide. Detect and surface in the menu bar rather than appearing broken.
5. **Context window.** Foundation Models shares ~4k tokens between input and output (verify at M2). Long emails overflow. Handled by paragraph chunking plus a hard length cap with a visible notice. `SystemLanguageModel.tokenCount(for:)` would measure this exactly but requires macOS 26.4, above our 26.0 deployment target and above the current dev machine (26.3.1), so chunking must estimate from character counts. Revisit if the floor moves.
6. **Model refusals.** Foundation Models occasionally refuses ordinary text. The guardrail turns that into a no-op rather than a mangled message. Log the rate. `SystemLanguageModel(guardrails: .permissiveContentTransformations)` exists and is the right fit for a correct-don't-generate workload; try it first at M2 before assuming refusals are unavoidable.
7. **Getting the user through the accessibility grant.** The system prompt cannot be relied on: it is the system's decision whether to show anything, and in testing it showed nothing. The setup window must therefore work for a user who has to add the app by hand with the **+** button in System Settings, which means naming that button, saying where the app lives, and detecting the grant the moment it lands. Treat the prompt as a bonus, not the path.
8. **TCC identity.** Permissions key off signing identity + bundle ID. Stable bundle ID and a Developer ID cert from day one, or dev builds re-prompt endlessly.
9. **A leftover sandbox container silently splits preferences in two.** `~/Library/Containers/dev.zirkelc.spellbee` survives from the sandboxed builds made under the old bundle ID, and the system refuses to delete it. No container exists for `dev.zirkelc.typoless`, which was never sandboxed, so this only matters for the old ID; the same trap applies to any ID that once had a sandboxed build. While it is there, `defaults write dev.zirkelc.typoless …` resolves to the container while the unsandboxed app reads the host domain, so a setting appears to be written and has no effect. Write the path instead: `defaults write ~/Library/Preferences/dev.zirkelc.typoless.plist …`, then `killall cfprefsd`.

## Why not the Mac App Store

The store was a goal until it was measured. It is not achievable, and the reason
is structural rather than a matter of getting the entitlements right.

The store requires the App Sandbox. A sandboxed app cannot use the accessibility
APIs this app is built on: no permission prompt is ever shown, the app cannot be
added by hand in System Settings, and the trust check always returns false.
Apple's forums carry the same finding from other developers, with no supported
workaround ([810677](https://developer.apple.com/forums/thread/810677),
[805780](https://developer.apple.com/forums/thread/805780)).

Magnet, Divvy and BetterSnapTool are not counter-evidence. They predate the
mandatory sandbox requirement and are grandfathered; the accessibility usage is
absent from their current binaries.

Measured locally across sandboxed and unsandboxed builds, with and without
`get-task-allow`, and with the trust check made both first and last in the
process. `tccd` answers identically every time:

```
ReqResult(Auth Right: Unknown (None), promptType: 1, DB Action:None, UpdateVerifierData)
Service kTCCServiceAccessibility does not allow prompting; returning Unknown
```

`DB Action: None` means no record is created, which is why the app never shows
up in the accessibility list at all.

So: one build, unsandboxed, hardened runtime, Developer ID, notarized, Sparkle
for updates. The same way Raycast, Alfred, Karabiner and Cotypist ship.

## Milestones

| # | Milestone |
|---|---|
| M0 | ✅ Skeleton, menu bar, dual scheme, permissions onboarding, overlay window shell |
| M1 | ✅ Double-⌘ global monitor + conventional hotkey, AX read/write, revert |
| M2 | ✅ Foundation Models correction, en/de, chunking, guardrail |
| M3 | ✅ Revert done early, in M1. Minimal edit application landed; each change is written as its own range replacement |
| M4 | ✅ Three tiers, per-line tracing, sweep, pulse on changed ranges, cancel on Escape and on focus change |
| M5 | ✅ Settings window: triggers and a shortcut recorder, languages, per-kind toggles, deny-list, safety and privacy |
| M6 | Sparkle wired in. Signing and notarization blocked on a Developer ID certificate, which does not exist yet |

M0-M5 is the app. M6 is shipping it.

### Releasing

The why of each step is in the script or file that does it; this is the list.

1. **The signing key and its backup.** Sparkle's private key is in the login keychain (service `https://sparkle-project.org`, account `ed25519`), with a backup in 1Password, Private vault, item "Sparkle EdDSA private key (ed25519)". `SUPublicEDKey` in `Config/Info.plist` is its public half. Other apps of the team sign their updates with the same key.
2. **`./Config/release.sh <version>`** builds Release with the version and a
   build number (the commit count, or `BUILD_NUMBER`), exports with Developer
   ID, notarizes, staples, zips and writes the signed appcast. It stops if the
   build number is not higher than the newest one in the appcast, because
   Sparkle compares build numbers, not versions.
3. **Deploy the site** (`cd www && pnpm run deploy`). The script has already put
   the zip and any deltas in the R2 bucket `typoless-releases`, which the
   site's Worker serves under `typoless.app/releases/`, and copied the feed to
   `www/public/appcast.xml`. Nothing is offered until the feed is live, so the
   downloads always arrive first. The feed comes from `TYPOLESS_FEED_URL`,
   set for Release only.
   Keep `build/releases`: the next release's deltas are made from it.
4. **After any package change, run `./Config/make-acknowledgements.sh`** and
   commit the result. It warns about vendored code it has no notice for.

Debug builds have no feed, so they never start the updater or show its menu
item. Release builds ask on the second launch whether to check automatically,
and the answer can be changed in General settings.

**Betas ride the same feed.** A version that says beta, which is what
`MARKETING_VERSION` says today, goes into the appcast's beta channel, and only a
build whose own version says beta asks for that channel. So one feed carries
both, a stable release is never offered a beta, and a beta is offered the next
beta as well as any stable release that follows it. The app decides in
`UpdateController`, the feed in `release.sh`, and both read the same string, so
1.0 leaves the beta channel behind without anyone editing either.

### A field that shows more than its text says

Slack deleted a user's emoji and left three blank lines where it had been, from
a correction that only wanted to lowercase one word. Four measurements found it,
and each one ruled something out.

- **The log.** `Field ignored an in-place edit, falling back` then `Corrected 101
  characters with 1 edits via wholeValue`. Slack claims `selectedTextSettable`
  and ignores the write, so every correction there goes through the fallback.
- **The counts.** The message with `:smile:` is 107 characters; the app read 101,
  which is the sentence without the emoji plus a trailing space and newline. And
  `kAXNumberOfCharacters` agreed with the short version, so nothing in the text
  said anything was missing.
- **The value.** `hello 😄 world` is reported as `hello \n\n world`: the emoji is
  exposed as two newlines, which is exactly where the blank lines came from once
  that string was written back.
- **The offsets.** Asked to select the three characters where a word sits in the
  value, Slack accepted, reported the same range back, and selected three
  characters two places further on. Its coordinates and its value's disagree, so
  replacing a range rather than the whole field is not possible there either.

The subtree tells the truth, in draw order: `AXStaticText "hello "`, `AXImage
"smile emoji"`, `AXStaticText " world"`. So the field is rebuilt from its parts,
with an image becoming the shortcode it was typed as, and that string is what
gets corrected and written back. Slack renders `:smile:` as the emoji again even
when the value is set through accessibility, so nothing is lost and nothing
looks different afterwards.

A rebuilt field gives up two things. Its user selection is ignored, since the
selection is in the value's coordinates and the correction is in the rebuilt
string's. And the in-place path is skipped for the same reason, which costs
nothing where it was already being ignored.

Where a part cannot be written as text at all, a file chip or a button, the
field is left alone with a message saying so. The guardrail could never have
caught any of this: it judges text, and none of this was in the text.

### Seven languages

Five datasets were added at once, about 60 cases each: French, Spanish, Italian,
Dutch and European Portuguese. 534 expected answers are reachable across all
seven, and `verify-dataset.sh` now reads every file in the folder rather than a
hardcoded English and German, so a new language is checked the moment its file
lands.

**Three guardrail gaps, each found by a case the verifier refused.**

- *Names and places were unreachable in five languages.* Only English and German
  carried the mid-sentence capital rule, so `je travaille chez google` could
  never become `Google`. Every language has it now.
- *An accent on a word that is already a word was refused.* `a` to `à`, `ou` to
  `où`, `la` to `là`: two real words one mark apart, which every test read as a
  word swap, the thing that keeps `is` from becoming `has`. Strip the marks and
  they are the same letters in the same order, which no word swap ever is. The
  result still has to be in the dictionary.
- *An apostrophe that joins two words* leaves a different number of words on
  each side, and that count is what stops a model adding or dropping one. Where
  the count differs because a mark changed, the two are compared with marks and
  spacing removed, so `l idee` and `L'idée` are one word each. Without it French
  could not fix an apostrophe in a word that also wanted an accent.

English and German did not move: 80%/90% and 72%/69%, the same run as before.

**Grammar groups** for the five are written from the grammar rather than from a
sweep: the forms of "to be", "to have" and the articles, grouped by tense.

**Which model is best is a per-language fact.** Guardrail on, exact match:

| language | Apple | Gemma 4 E4B | Qwen3.5 2B | best |
|---|---|---|---|---|
| English | 80% | 43% | 41% | Apple |
| German | 72% | 68% | 37% | Apple |
| French | 71% | 66% | 31% | Apple |
| Spanish | 53% | 73% | 39% | Gemma |
| Italian | 56% | 81% | 32% | Gemma |
| Dutch | 77% | 62% | 25% | Apple |
| Portuguese | 53% | 66% | 28% | Gemma |

Gemma finds more fixes in every language, English 92% against Apple's 90%,
Italian 98% against 61%, and in four of the seven it pays for them: in English it
made 93 unrequested changes against Apple's 27 and left 19 of 29 correct messages
alone where Apple left 28. More fixes with more damage is not better, which is
why the recommendation is exact match and never a model that alters more text
that was already right. The older note that Gemma leads "by roughly 15 points"
was about fix recall and does not survive contact with exact match.

Qwen wins nothing, in any language, on any measure.

The Languages page carries the result as a mark next to each language: a green
check when that language already uses the model that measured best for it, a
yellow warning when something else did. The sentence is in the tooltip.

**A run that never happened reads exactly like a terrible model.** The first
sweep of the five reported 0% recall in 0.00 seconds per case. The eval's
detector was the default one, which enables English and German only, so every
French line was skipped as a language the user had not added. The pipeline now
takes the run's languages, and the table has a `skip` column so a silent skip
cannot be read as a score again.

### M5 notes

**The guardrail is no longer a setting.** It was "Strict mode" on the
Corrections page, and it is now always on, with a debug-build menu item for the
one job the off position did well: seeing what a model really returned.

Measured on Apple's on-device model with the shipping wording, off against on:
off buys 1 English fix and 7 German ones, and costs 15 and 22 changes nobody
asked for (en 27 to 42 in 12 cases to 18, de 13 to 35 in 6 cases to 12). The two
worst answers the app has ever applied, a reply returned entirely in capitals
and Apple's schema text written into the message, both reached the field with it
off. A switch whose off position is worse on every measure a user has is a
trap, and the person who flips it is the one least likely to connect the later
mess to it.

**Telling the model which rules are off does not work.** The obvious
alternative, since a switched-off rule meant nothing at all while the guardrail
was off. One sentence per rule, in the language of the text, appended to the
instructions, measured as the same cases asked both ways. The count that matters
is the changes the model proposed that touch the switched-off rule, taken before
the guardrail sees them:

| rule off | lang | silent | told | exact match, guardrail off |
|---|---|---|---|---|
| noun capitals | de | 94 | 86 | 70% → 58% |
| commas | de | 24 | 23 | 70% → 67% |
| apostrophes | en | 15 | 15 | 78% → 79% |
| sentence endings | en | 2 | 0 | 78% → 76% |

The model ignores a prohibition between 91% and 100% of the time and charges up
to 12 points of exact match for being asked. That is the same finding as every
earlier sweep: naming a rule to a model this small costs more than it buys. The
harness keeps the flags (`--disable-rule`, `--tell-model`) and the two columns,
so the question can be re-asked of a different model rather than argued about.

**A mark at the edge of a change is asked about separately.** With the rules
always applied, a change refused for one switched-off rule takes everything else
in the same word with it, and that is not rare: 20 of 94 refusals with German
noun capitals off, 5 of 24 with commas off, 6 of 15 with English apostrophes
off. `gruesse` to `grüße,` is two umlauts and a comma in one change.

Only the marks at either end are taken off, and only where the user wrote none
there. Cutting by character was tried first and is unsafe: that same change
aligns as `u` becoming `üß` and `sse` becoming `,`, so keeping the allowed half
writes `grüßesse` into the text. The pieces are applied and compared against the
change they came from before any of them is used.

What it buys is small and worth naming honestly. With German commas off, fix
recall goes from 64% to 65%, about three corrections that used to disappear with
the comma next to them. With noun capitals off it recovers nothing, because
those changes are entangled inside the word rather than sitting at its edge, and
nothing can separate `buero` becoming `Büro` into an umlaut and a capital
without inventing a spelling. With everything allowed, which is how the app
ships, the datasets do not move at all: en 80% and de 72% exact match, the same
run as before the change.

**A settings write that is not a property list fails silently.** Each language's
entry was built with `["model": value.model?.rawValue as Any]` and then run
through `compactMapValues { $0 }`, which does not strip it: the closure returns a
non-optional `Any`, so a boxed `Optional.none` survived into the dictionary. User
defaults refuses the whole write in that case and says nothing, so every change
to a language's rules was discarded the moment it was made. The key is now
omitted rather than present and nil. Worth remembering that `as Any` on an
optional produces a value that looks fine everywhere except a plist.

**Three pages, not one.** Models, Languages and Corrections were one table that
answered three questions: what can run, what to detect, and what to change. Which
model is the default has nothing to do with whether a comma is wanted, and
downloading several gigabytes should not be a side effect of choosing something.

**A language is added, not switched on.** The app knows more languages than
anyone writes in, and a page of seven checkboxes where two matter has to be read
every time. What is not added is not detected, not corrected, and does not appear
under Corrections.

**Whether a model is downloaded is asked of the cache**, at
`~/.cache/huggingface/hub/models--<org>--<name>/snapshots`, and a revision counts
only if it holds `.safetensors`, since a directory can exist with the download
half done. Remembering it in settings would go wrong the moment someone cleared
the cache, and would miss a model another MLX app had already fetched.

**One window width for every page.** Sizing each page to its own content made the
window jump about as the toolbar was clicked, which reads as the app losing its
place. Height still follows the page, since that never moves under the pointer.

**Each language is a heading in the table, opening to show its rules.** It was a
list of languages beside a table of rules, which left the reader to work out that
one drove the other. The window measures itself from the page rather than once at
selection, since a section opening makes the page taller than the window it was
sized for.

**Languages and corrections are one page, because they were one question.**
Which corrections make sense is a property of the language, not of the app:
capitalised nouns and umlauts mean something in German and nothing in English,
and a single global list of rules could only ever offer both to everybody. Rules
are now per language, each shown with an example in that language, because "noun
capitals" is an abstraction and `ein test` becoming `ein Test` is not.

**Nine rules replace four kinds.** The four described what the classifier could
tell apart rather than anything a person wants to decide: "punctuation" bundled
the comma someone forgot with the full stop they left off on purpose. Commas,
sentence endings, apostrophes, other punctuation, sentence capitals, noun
capitals, umlauts, typos and spacing are each their own answer.

**Two of them are told apart by position rather than by content.** A capital is
a sentence capital if what precedes it is nothing or a full stop, and a noun
capital otherwise. The consequence is worth knowing: nothing here knows that
`Anna` is a person and `test` is not, so turning noun capitals off in German
also stops a name being capitalised mid-sentence. Pinned in the `TypolessTests`
target.

**The global full stop switch is gone**, because the per-language rule replaced
it. Leaving both in place was a real bug for the hour it existed: `settings(for:)`
passed the global answer as an override, which put full stops back into a
language that had just switched them off. An app override is now genuinely an
override, nil unless that app disagrees.

**A model can be chosen per language**, defaulting to the one under Corrections.
Containers are held per model and loaded on demand, so the usual case of one
model everywhere still holds exactly one, and a second is only ever loaded if a
language actually names it.

**Five languages are offered untuned.** French, Spanish, Italian, Dutch and
Portuguese use the English wording with the language named, and have never been
scored. `isTuned` records that, the list shows it, and the page says so, rather
than leaving someone to find out. Adding a dataset for one of them is what would
change it.

**One `Preferences` object owns every setting.** They used to be read out of
`UserDefaults` wherever they were wanted, which is fine for two and unworkable
for twenty: nothing can observe a change, and the default for a missing value
gets written out in several places and eventually disagrees with itself.

**Two change hooks, not one.** The first version fired a single "something
changed" callback that rewired the triggers and rebuilt the corrector. Rebuilding
evicts several gigabytes of weights and loads them again, so turning off a
checkbox cost a multi-second reload. Now only the settings that genuinely feed
the corrector, the backend, the model, the guardrail and the languages, cause
one. Everything else is read afresh at the start of each correction and takes
effect on the next keystroke.

**Settings arrive per correction, not per corrector.** `AppSettings` is passed
into `corrections(for:settings:)` rather than fixed when a corrector is built,
because the answers differ by app and the user is in a different app each time.

**A declined kind is skipped, not rejected.** `rejectedCount` measures how far
the model strayed, which is what decides whether a chunk can be trusted at all.
A change the user asked us not to make says nothing about the model, so counting
it would make a well-behaved model look like a rewriting one and throw away its
other corrections.

**An edit that needs two permissions lands only with both.** A misspelled word
at the start of a sentence ("teh" to "The") is a spelling fix and a capital in
one change. With capitalisation off, the whole change is refused and the word
stays as it was, rather than the capital slipping through with the fix. Pinned
in the `TypolessTests` target.

**The shortcut is recorded, not chosen from a list.** Which combinations are
free depends on the system's own shortcuts, the keyboard layout, and whatever
else is running, and ⌥⌘Space already proved that a shortcut can be claimed and
still lose. Letting the user press it is the only honest way to find out. The
key's name is asked of the current layout through `UCKeyTranslate` so a German
keyboard shows the key that will actually be pressed.

**Launch at login is not stored.** `SMAppService` owns it and the user can turn
it off in System Settings without telling us, so it is read back rather than
mirrored into a copy that would slowly become a lie.

**The double tap works on any of ⌘, ⌥, ⌃ or ⇧**, which turned out to depend on
something already broken. The guard against firing while someone is typing used
a global `NSEvent` keyDown monitor, and those never fire without Input
Monitoring, so it had been doing nothing. That was survivable with Command,
which is rarely tapped alone, and would be unusable with Shift, which is pressed
for every capital letter. It now compares the session's own keystroke counter,
`CGEventSource.counterForEventType`, at the moment of each tap. That needs no
permission, and it counts synthetic keystrokes too, which is how it can be
tested at all. Shift still carries a warning in the UI, because the guard only
covers keys pressed between the taps.

**Pages are a fixed width centred in the window**, rather than filling it.
Letting the form stretch pushes every label to the far left and leaves a ragged
gap on the right.

**A real `NSToolbar` in its preference style, not a SwiftUI `TabView`.** Icons
above their labels across the top is what a Mac settings window looks like, and
SwiftUI only produces it inside a `Settings` scene, which this app cannot use:
its windows open from a menu bar item, which is a direct call rather than an
environment action that only exists inside a view hierarchy. Each page is sized
to its own content and the window grows from its top edge, so the title bar
stays put. Pages use `.formStyle(.columns)`, giving right-aligned labels and a
single column of controls, rather than the rounded grouped boxes, which read as
iOS rather than as a Mac settings window.

**Settings pages can be drawn without running the app.** `--render-settings
<dir>` in debug builds renders each page to a PNG and quits. Screenshotting the
real window needs a Screen Recording grant, which a build script does not have
and should not ask for; rendering the views is our own drawing rather than the
screen's, so it needs no permission and no window. Its one limit is that
`ImageRenderer` cannot draw AppKit-backed controls, so checkboxes and lists come
out as placeholder glyphs. It checks layout, alignment and wording, not controls.

### Measuring the prompt

`Eval/` is a SwiftPM executable. `./build-metallib.sh` once, then `swift run`.
Flags: `--language --model --variant --guardrail on|off|both --limit --failures`.

It reuses the engine rather than copying it: `Sources/typoless-eval/Engine/`
holds symlinks to the real files, so the prompt under test is always the
shipped prompt. Renaming or removing an engine file means adding or dropping
the matching symlink. `EvalPipeline` mirrors the correctors step for step
because they read the prompt straight out of `CorrectionLanguage` and take no
prompt argument, so variants cannot be swept through them; the prompt itself is
never duplicated.

Adding a language is one dataset file plus one `CorrectionLanguage` case. Adding
a model is one `LocalModel` case. Nothing in the harness names either.

Measured with the guardrail on, 54 English and 53 German cases, 13 negatives
each:

| model | lang | exact | fix recall | untouched-correct | med s |
|---|---|---|---|---|---|
| Apple on-device | en / de | 61% / 62% | 74% / 75% | 12/13 / 12/13 | 0.38 / 0.46 |
| Gemma 4 E4B | en / de | 61% / 62% | 88% / 90% | 11/13 / 12/13 | 0.56 / 0.69 |
| Qwen3.5 2B | en / de | 22% / 53% | 16% / 70% | 12/13 / 13/13 | 0.27 / 0.31 |

Gemma leads recall by 14 to 15 points at 1.5x the latency, and is deterministic
run to run where Apple's varies by about 2 points. Qwen3 4B was removed from the
menu: 18% English recall and none of 24 punctuation errors fixed.

Turning the guardrail off costs 3 to 7 points of German exact match and roughly
doubles false-positive cases. What it catches, from the eval rather than from
first principles: a model stripping the backticks off `pnpm install`, `@chris.cook`
becoming `Chris. Cook`, `Passt dir` becoming `Passt ihr`, an English question
silently translated into German, and both backends leaking fragments of their
own prompt into the middle of an email.

Two costs. `sorry ,my mistake .` is refused because the diff misaligns on the
space before the comma and produces nonsense atoms; that one fails safe, and
closing it means making the atom diff whitespace-aware.

The other, `wendesday` to `Wednesday`, was the spelling distance counting the
capital as a third edit and going over the limit of two. The distance now
ignores case, which loses nothing: a change that is only case never reaches that
check, having been classified as capitalisation several steps earlier.

Re-scored offline over every stored model output rather than guessed at: of 272
cases where a model changed something, three results move and exact matches go
from 112 to 113, with no regression. The obvious accompanying fix, not letting
capitalisation fixes count towards a chunk's trustworthiness, was measured too
and is worse: it throws away whole chunks whose corrections were legitimately
all capitalisation.

Three holes the eval found, all since closed, all measured the same offline way
at no cost to any real correction (113 exact to 114):

- **Symbols were stripped alongside punctuation**, which made every symbol
  interchangeable with every other. `5 €` to `5 $` and `🎉` to `😀` both reduced
  to the same letters on each side and passed as punctuation changes. Only
  punctuation is stripped now. A genuine symbol substitution such as `->` to `→`
  is refused as a result, which is the right answer: that is a rewrite.
- **Junk appended to a word passed as a typo.** Apple's model returned `Danke` as
  `Danke퀎4`, two edits away with a matching first letter. A spelling fix now has
  to stay in the alphabet the word was written in.
- **Literal emoji were not protected spans**, only `:shortcode:` form, though
  step 4 always said they should be. Which emoji someone chose is not a spelling
  question.

Two things the casing relaxation exposed, both worth knowing:

- On a chunk a model **translated**, one more accepted edit tips
  `rejectedCount <= accepted.count` and the chunk is applied in part rather than
  dropped whole, which is the mixed-language mess `isTrustworthy` exists to
  prevent. Seen once, on a message that was half English and half German.
- `hause` to `häuser` has always been accepted at distance two. It looked
  blocked only because a model that capitalised it spent a third edit on the
  capital. So the same word change was refused or applied depending on where in
  the sentence it appeared. Closing it needs a rule about word endings rather
  than a bigger or smaller budget. Pinned in the `TypolessTests` target so it
  cannot change unnoticed.

**Unfinished text leaked the framework's own instructions** (2026-09-22). A
message that stops mid-sentence ("Very nice, shouldw e add") came back as
"…should we add a response format in json. name: CorrectedText schema: {".
Guided generation appends its schema instructions straight after the prompt,
and with no end to the sentence the model read them as more of the text. It
happened on 17 of the 182 cases, 14 of them in the new `unfinished` tag. What
was tried, on Apple's model, correct cases with the guardrail on / off:

| User turn | en | de | Leaks |
|---|---|---|---|
| Shipping, text bare | 76 / 63 | 59 / 52 | 17 |
| Line break after the text | 72 / 67 | 63 / 57 | 8 |
| "(End of text.)" after it | 66 / 31 | 47 / 38 | 4 |
| An instruction never to finish the sentence | 67 / 59 | 55 / 49 | 14 |
| **Text in quotation marks, then a line break** | **74 / 71** | **60 / 58** | **0** |

Quoting ships for Apple's model only. Gemma has nothing appended to its
prompt and lost 13 cases to the quotes (en 42 to 34, de 57 to 52, guardrail on).
Telling the model not to continue made things worse in every column, so the
instruction was not added.

Two guardrail changes came out of the same case. A space typed one letter late
("shouldw e") is spacing now: two neighbouring changes that together only move
whitespace are judged as one. And words written past the end of a chunk are
cut off before the rest is judged, counting as one refusal, so a fix on the
last word survives a continuation after it.

**Grammar is a rule of its own.** "wegen dem termin" came back as "wegen des
Termins", and it passed only by looking like a typo: one letter changed, first
letter kept. Bigger forms ("hat" to "haben") were refused, and turning Typos off
took grammar with it. A changed word is now grammar when only its ending changes
(two shared letters at least, half the shorter word, endings of at most three
letters) and both words are in the Mac's dictionary for the language. The
dictionary is what separates "dem" to "des" from "helo" to "hello", which has
the same shape. Irregular forms ("was" to "were", "ist" to "sind") change the
stem and stay refused. Stored rule sets now record which rules the user has
seen, so a rule added later starts on.

The datasets gained 14 `grammar` cases and an `alternatives` field for cases
where the language accepts two forms. Apple's model fixed 14 of the 15 grammar
cases with the shipping prompt, so the prompt does not mention grammar.

**A reply in capitals passed word by word** (Chrome, 2026-09-22). "we should
sue the ectual enums here" came back entirely in capitals, and every word read
as a capital fix on its own. A chunk is now refused when the reply turns at
least three words, and more than half of all its words, into capitals. Real
fixes ("api" to "API") touch a word or two. The dictionary could not settle it
per word, since it knows "api" and "pdf" in lower case, and it accepts any word
written in capitals, which had also let "ENUMES" pass as grammar. It is now
asked about lower case only.

Refined the same day: only a reply with every word in capitals is refused (at
least two words of two letters, protected text left out, and not where the user
wrote in capitals). A share-based threshold also refused "API, SDK and CLI
docs", a line of real acronym fixes.

The same case showed that a wrong first letter was always refused, so
"ectual" could never become "actual", nor "hte" become "the". A first letter
may now change when the word is not in the dictionary, the fix is, and the
length stays the same. A non-word has no meaning to swap; the length rule
keeps tool names safe, since "pnpm" and "oxlint" are not in the dictionary
either and removing letters from their front makes "npm" and "lint". A real
word keeps the rule: "sue" to "use" is a typo in fact, but it has the shape of
"on" to "no". The datasets carry `first-letter`, `tools` and `capitals` cases
for all of this.

Two more first-letter cases were opened on purpose: two letters traded at the
start are a typo even between real words ("sue" to "use"), with nothing else
changed. "on" to "no" has the same shape; that is left to the model's context,
the same risk already taken with "now" to "not". Apple's model does not make
the "sue" fix on its own yet, so the rule only lets it through when it does.

**Grammar groups** cover what the ending test cannot: forms of one word that
share no ending, "was" to "were", "a" to "an", "ist" to "sind", "der" to "dem".
A change inside one group is grammar; a change between groups ("is" to "has")
is a different word and stays refused. Grouped by tense, never by verb, since
"is" to "was" is a change of meaning. English and German only, the two
languages with datasets. 12 `grammar-group` cases, 8 fixes and 4 negatives:
all pass on Apple's model with both guardrail settings.

Still open: "update-cart tool" came back as "Update-Cart Tool", which passes as
names. The dictionary cannot tell names from words here: it knows "google",
"apple", "slack" and "english" in lower case, so refusing capitals on known
words would refuse "English" too.

### M3 and M4 notes

**The corrector hands back changes, not corrected text.** `Corrector` returns
`[TextEdit]` instead of a `String`. That one signature is what makes minimal
writing possible: a finished string forces the caller to overwrite the field,
and everything in it that is not plain characters goes with it. Callers that
genuinely want the result keep a default `correct(_:)` built on top.

**Three failure modes, told apart.** Writing each edit on its own means each one
can fail on its own, and the three cases are not the same thing:

- The field ignored the *first* edit. Nothing was written, so a fallback tier
  can start from a clean field.
- The field ignored a *later* edit. The remaining edits sit at lower offsets and
  are unaffected, so they carry on and the pass is reported as partial.
- The field holds something other than what was written *or* what was there
  before. It has done something this code does not model, so the pass stops
  rather than writing further edits into text whose shape is now unknown.

Only the first is a fallback. Treating the third as one would splice a stale
string over a field that had moved.

**The selection has to be put back before falling back.** Trying the edits
leaves the selection on whichever one was attempted last. Pasting is aimed at
the current selection, so without restoring it first a fallback would replace
text the user never offered.

**Undo is now itself a minimal edit.** The revert record keeps the whole field
before and after, and `TextDiff.differingSpan` trims the matching head and tail,
so putting the original back touches only the span that changed. It refuses
outright if the user has typed since, because undoing then would take their own
words with it.

**Escape is a promise that nothing gets written.** The model call runs as its
own cancellable task, and the correctors check for cancellation between chunks.
Cancellation is cooperative, so a model already generating has nowhere to check
until it is finished; the engine therefore treats a cancelled task that returned
anyway as a refusal, and writes nothing.

**Global `NSEvent` key monitors do not work here.** Escape was first watched for
with `addGlobalMonitorForEvents(matching: .keyDown)`. It never fired once, with
accessibility granted and the double-tap trigger's own modifier monitor working
from the same process. It reports no error. Escape is now claimed through
Carbon's `RegisterEventHotKey`, which needs no permission and consumes the key,
so during the second or two a correction runs Escape means "stop" and nothing
else. Worth knowing that the modifier trigger's guard against ⌘C-then-⌘V uses
the same kind of monitor for its keyDown half, so that half is presumably dead
too; the mouse half is fine.

**⌥⌘Space was a broken default and looked like a working one.** It is the
system's "show Finder search window" shortcut. Registration succeeded, the
trigger fired, the correction ran, and Finder came forward at the same time, so
the guard against the frontmost app changing threw every result away. A
shortcut can be claimed and still lose. Default is now ⌃⌥⌘Space.

**Carbon offers every registered shortcut to every installed handler.** With one
shortcut that never showed; with two, pressing Escape also fired the correction
trigger. Each handler now checks the hot key id and returns
`eventNotHandledErr` for anything that is not its own.

**The pulse asks the field where the words ended up.** Rects gathered before the
write describe text that has since moved. `landedRanges` displaces each change
by however much the changes before it grew or shrank the text, and the field is
asked for the bounds of those. Green rather than the accent colour, so "this
changed" cannot be read as another sweep of "this is being read".

### M2 notes

**The model is never asked where its changes are.** The plan originally had it
return typed edits with ranges. It returns only the corrected sentence, and the
two versions are compared here. Small models are poor at character offsets, and
a wrong offset corrupts text silently instead of failing; comparing strings is
exact and free. It also means the guardrail never has to trust the model's own
account of what it did.

The comparison works on runs of whitespace and non-whitespace, so a change lands
on the word it belongs to. An insertion is absorbed into an adjacent change when
only spacing separates them, because a correction can split one word into two
("tim,i" to "Tim, I") and judging the halves separately accepts one and refuses
the other, silently deleting a word. Only insertions are absorbed: joining two
substantive changes because a space sits between them chains unrelated
corrections into one oversized change that is then refused as a whole.

A change is allowed when it is only spacing, only punctuation, only
capitalisation, or a spelling fix that keeps every word in place. Spelling
additionally requires the first letter to match, without which "is" to "has"
reads as a one-character fix and quietly changes the sentence.

**A chunk that had more changes refused than accepted is dropped entirely.**
Keeping the survivors of a rewrite is worse than doing nothing: dropping all but
one word of a translated sentence leaves two languages mixed together. Language
detection on the result is a second guard for the same failure, since a fluent
translation changes every word legitimately as far as spelling is concerned.

URLs, emails, handles, hashtags, code spans and emoji shortcodes are found in the
original and used to veto changes overlapping them. They are not hidden from the
model: text with holes in it reads as broken and makes its other corrections
worse.

Guardrails are set to `permissiveContentTransformations`, sampling is `.greedy`,
and a fresh session is used per chunk so the context never accumulates.

**The model is instructed in the language of the text.** Told in English to
correct German, it fixes the obvious misspellings and then leaves sentence
capitalisation, missing umlauts and missing commas alone. The same request
written in German, naming the rules that language actually has, recovers all
three. Measured on the same samples, changing only the instructions:

| Input | English instructions | German instructions |
|---|---|---|
| `das ist ein schoener tag` | `Das ist ein schoener Tag` | `Das ist ein schöner Tag` |
| `ich glaube das wir das schaffen wenn alle da sind` | unchanged | `Ich glaube, dass wir das schaffen, wenn alle da sind` |

The instruction wording is tuned by measurement, not taste. Small edits move
behaviour more than they appear to, so re-check on real text after changing it.

`permissiveContentTransformations` reduces refusals but does not end them: the
model still turns down ordinary text, consistently for a given wording, so
retrying the identical request is pointless. A declined chunk is retried once
with the English instructions, which answers often enough to be worth the second
round trip. A chunk that is declined twice is left as the user wrote it.

The `TypolessTests` target checks all of the above without a model:

```sh
xcodebuild test -project Typoless.xcodeproj -scheme Typoless -destination 'platform=macOS'
```

### Comparing backends

**Menu ▸ Correction Model** switches between Apple's on-device model and a
downloaded one. Both get the same instructions and both are judged by the same
guardrail, so the only variable is the weights.

| | Apple on-device | Downloaded |
|---|---|---|
| Size | already present | 1.6-4.8 GB |
| Guided generation | yes, via `@Generable` | no, so the reply needs unwrapping |
| Refusals | occasional, on ordinary text | none seen |
| Per-chunk latency | 0.43-0.65s | 0.58-0.78s (Gemma 4 E4B) |

Measured over five English and German samples, same instructions and same
guardrail on both:

- **Gemma 4 E4B** produced the better result on four of five. Its margin comes
  from finishing sentences with punctuation, catching `your` → `you're`, and
  capitalising a sentence-initial `Wir`. It lost the one case where its proposal
  was refused as a rewrite.
- **Qwen3.5 2B** produced the better result on one of five and left two samples
  untouched. It is also a vision-language model, which may not help it here.
- **Apple's** is the most conservative of the three and the only one that
  restored `koenntest` → `könntest`.

Latency is close enough that speed is not the deciding factor, which was not the
expectation going in.

None of the three appeared to restore an umlaut mid-word (`buero` → `Büro`,
`pruefen` → `prüfen`). That was not the models: all of them proposed the
correction and the guardrail threw it away, because `buero` → `Büro` costs three
edits once the capital, the umlaut and the dropped `e` are counted separately,
against a threshold of two. `koenntest` → `könntest` costs exactly two, which is
why that one alone ever survived. Umlaut expansion is lossless, so the guardrail
now folds both sides and compares, settling the question exactly rather than by
distance.

Worth generalising from: a weakness that appears in every backend at once is
more likely to live in the code they share than in any of them.

Five samples is thin evidence, and most of Gemma's margin is one systematic
habit rather than better judgement. Worth re-running on real text before
treating it as settled.

Nothing is fetched when a model is selected. The weights arrive on the first
correction after that, which is when the user has actually asked for the thing
that needs them. Switching away unloads them, since they are the largest thing
this app ever holds.

Without guided generation the reply arrives wrapped: a `<think>` block, a "Here
is the corrected text:" preamble, or quotation marks. Each would read as an
enormous edit and be refused, so they are stripped before comparison. Qwen models
are asked to skip the reasoning block, which for a task this small is most of the
generation time.

Two build notes. `mlx-swift` ships a build plugin, so a command-line build needs
`-skipPackagePluginValidation -skipMacroValidation`; Xcode asks once and
remembers. And the dependency is large: expect the first build to take minutes.

### M1 notes

Default conventional shortcut is ⌥⌘Space. Plain ⌥Space is the obvious choice
but launchers commonly hold it, and losing the registration is silent.

Revert arrived here rather than at M3. Whole-field scope means an accidental
trigger replaces everything the user typed, and the safety net should not be the
last thing added.

Writing back is a three-tier fallback, and every tier confirms itself by reading
the value back. A successful `AXError` means the app accepted the message, not
that it acted on it, so trusting the return code makes the app claim corrections
it never made:

1. Replace the selection. Rich text, links and mentions survive, and the edit
   lands in the host app's undo stack.
2. Set the whole value. Flattens formatting.
3. Paste. Puts the text on the clipboard and presses ⌘V, then puts the clipboard
   back.

Tier 3 exists because Electron and other Chromium-based apps report both
`AXSelectedText` and `AXValue` as settable and then ignore every write. Measured
in `com.t3tools.t3code`: `selectedTextSettable=true valueSettable=true`, both
writes accepted, neither changed anything. Those apps do handle paste, because
it arrives as a real keystroke rather than an accessibility message.

Which tier an app needs is worth caching per bundle ID rather than rediscovering
on every correction, since tiers 1 and 2 each cost a confirmation timeout before
failing. Not done yet.

`kAXSecureTextFieldSubrole` is a C macro that does not reach Swift, and it is a
subrole rather than a role. Password fields are detected by comparing
`kAXSubroleAttribute` against the literal `"AXSecureTextField"`.

The menu bar item is an `NSStatusItem` built directly on AppKit, not a SwiftUI
`MenuBarExtra`. The SwiftUI version drew and updated its icon correctly but its
menu would not open, and the icon it draws cannot be animated, which the
progress indicator needs. The setup window is an AppKit window for the same
reason: opening it from the menu is then a direct call rather than a round trip
through an environment action that only exists inside a view hierarchy.

Writing back replaced the whole selected range in one go, which left the
rich-text risk open. Closed at M3.

### M0 notes

One scheme, `Typoless`, with `Debug` and `Release`. The project briefly carried a
sandboxed pair alongside an unsandboxed one, on the assumption that the store was
reachable; measuring that assumption removed the reason for the split.

The Xcode project uses a synchronized folder group, so new files under `Typoless/`
are picked up without touching `project.pbxproj`.

`kAXTrustedCheckOptionPrompt` is imported into Swift as a mutable global that
Swift 6 will not let concurrent code read. `@preconcurrency import
ApplicationServices` makes it reachable via `takeUnretainedValue()`.

The trust check with the prompt option runs as the process's first accessibility
call, in `PermissionsModel.init`. It bought nothing observable in testing, but the
offer is tied to a process's first request, so spending that request on a plain
`AXIsProcessTrusted()` can only lose.

`Config/make-app-icon.swift` generates the placeholder icon. It draws into an
explicitly sized `NSBitmapImageRep`: rendering through `NSImage.lockFocus` picks
up the display's backing scale and silently produces everything at 2x, which
`actool` rejects by dropping `CFBundleIconName` from the built `Info.plist`
while still reporting a successful build.

Verified: the scheme builds clean; the built app is unsandboxed and keeps bundle
ID `dev.zirkelc.typoless`; `CFBundleIconName` is present; a first launch presents
the setup window; a later launch stays silent in the menu bar.

## Quick Fix

Replaces typos as they are typed. The user lists typos they make often (`chnage → change`). While the feature is on, a listen-only `CGEventTap` sees each key press, and `TypingFixer` collects the current word. When a space or a closing punctuation mark ends a listed word, the word is replaced. No model runs.

- **What is kept.** Only the current word, in memory, cleared at each space, click, caret key, shortcut and app switch. Nothing is logged except that a fix was made, without the word.
- **Whole words only.** Letters after a slash, an at sign or a full stop belong to a link, a handle or a file name, and are not collected until a space starts a new word. Return and Tab end the word without a fix, because deleting and retyping a Return can send a message.
- **The field is checked first.** The fix waits 40 ms, so that the app has taken the key, and then reads the text before the caret through Accessibility. The text must end with the typed word and the key after it, preceded by a space, a line start or an opening bracket. This protects against the system's own autocorrect and text replacements, which in native apps change the word at the same space: deleting by the key count alone would then delete the wrong characters. When the field cannot be read (Electron apps that expose no focused element, terminals), the keys alone are trusted, also for the first word after a click or an app switch. The caret can then be right after letters that were there before, but that is rare when a whole listed typo follows, and the fix is in view.
- **Fast typing.** Plain text typed while the fix waits is deleted with the typo and typed again after the fix. A caret key, a deletion or a click in that time cancels the fix.
- **Writing.** The fix is typed as backspaces and then the fix as Unicode key events, which every app takes, Chromium and Electron included, and which puts the fix in the app's own undo history. The events carry a marker in `eventSourceUserData`, so the tap does not collect them as typing. They have no modifier flags, so a Shift that the user still holds cannot change them.
- **The flash.** After a fix, the field is read again until it ends in the fix, and the fixed word gets the green mark that a correction puts on the words it changed. A switch turns it off. A field that cannot be read cannot say where its text is, and gets no flash.
- **Where it does not run.** Password fields (secure event input, and the `AXSecureTextField` subrole), the apps that the app policy excludes, Typoless's own windows, and while the app is paused.

## Deferred out of v1

| Item | Why deferred | Revisit when |
|---|---|---|
| ~~**MLX Swift backend**~~ | No longer deferred. Built once Apple's model proved uneven on German, so the two can be compared directly. See below. | — |
| **Intel Mac support** | Explicitly out of scope. Foundation Models requires Apple Silicon regardless. | Never, unless the MLX backend lands. |
| **`NSSpellChecker` pre-pass** | Would not catch the non-obvious issues this app targets. Its only value was skipping the model on clean text. | If per-invocation latency proves intolerable and a cheap "is anything wrong at all" gate is worth the false negatives. |
| **`CGEventTap`-based trigger** | Passive `NSEvent` monitoring covers double-⌘ without consuming events, so the tap's Input Monitoring grant and MAS review risk buy nothing. The listen-only tap that Quick Fix uses is not a trigger, and is attached only while that feature is on. | Only if a trigger that must swallow its keystroke is ever wanted. |
| **Languages beyond en/de** | Scope. | After v1 ships; cheap for any language Apple Intelligence already supports. |
| **Selection-only / paragraph-only scope modes** | Whole field chosen for v1. Selection-first still works when the user selects text. | If whole-field proves too blunt on long fields in real use. |
| **Licensing / paywall scaffolding** | Monetization undecided. | Before any public release. |
| **Mac App Store** | Not achievable: the sandbox it requires makes the accessibility APIs unusable. Not a deferral so much as a closed door. | Only if Apple ships a sandbox-compatible way to read and write text in other apps. |
| **Per-app correction profiles** | Deny-list covers the v1 need. | If per-app tone or strictness turns out to matter. |

## Open questions

- Monetization: free, paid, or personal tool. Blocks nothing until M6.
- A Developer ID certificate does not exist yet; only an Apple Development one.
  Needed for notarization at M6, for nothing before it.

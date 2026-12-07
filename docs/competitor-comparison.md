# Tapguard vs. competitor safety apps — detailed comparison

> Sept 2026. Five personal-safety apps, same problem space, very different
> design philosophies. This doc explains how each one actually works in
> practice — not just feature checklists — so we can argue from the same
> mental model when picking which paths to copy, which to avoid, and where
> Tapguard's choices are deliberate.

---

## 1. bSafe (Norway, ~2015)

### What it does

Personal safety app for individuals + small teams. Originally pitched as
"SafetiPin-with-tracking". Strong presence in Scandinavia and the UK.

### How it actually works

- **SOS**: single red button. Holding it sends your live location + audio
  + video stream to every contact in your "Safety Network" (anyone you've
  added, no opt-in by them). Stream is server-hosted (bSafe's cloud), so
  contacts get a link to a web page even if they don't have the app.
- **Follow Me (Walk With Me)**: pick a contact, pick a duration, the
  contact gets a tracking link. If you don't tap "I'm OK" before the
  timer ends, **all your contacts get the SOS automatically**. No
  grace window — the moment the timer hits zero, SOS fires.
- **Voice activation**: trained wake-word ("bSafe help"). Always listening
  on Android. Drains battery + raises background-process restrictions on
  modern Android.
- **Fake Call**: pre-record a voice clip, schedule it 5–60 minutes out,
  phone rings with your clip playing.
- **Guardian Live**: contacts see your real-time GPS even when no SOS
  is active, if you enable "background location". This is the silent
  feature bSafe markets hardest to parents of teens.

### Design philosophy

bSafe is **broadcast-first**. The assumption is "more recipients = safer".
Every SOS hits every contact. The 24/7 response-center (paid, ~$10/mo)
sits between you and a real human dispatcher.

### Where Tapguard differs

| | bSafe | Tapguard |
|---|---|---|
| SOS recipients | All contacts | The contact YOU picked for THIS session |
| Timer expiry | Fires instantly | 30 s "Are you OK?" prompt first |
| Live streaming | Yes (server-relayed) | Out of scope — no 3rd-party video |
| Voice activation | Always-on wake word | Off by default, 5× vol-down as opt-in trigger |
| Background GPS | On for "followers" | On only during active sessions |

The **single-contact-per-session** model in Tapguard is a deliberate
rejection of bSafe's broadcast model. Reasons:

1. Less spam to non-relevant contacts — your barista doesn't get an SOS
   because you used a 30-minute timer on the way to the dentist.
2. The 30 s grace window only makes sense with one contact — three
   contacts all trying to call you in a 30 s window is a worse
   experience than one contact calling.

The **"fire SOS instantly at timer expiry"** behaviour is what
[[feedback-no-accidental-trigger-sos]] vetoes. Tapguard's prompt-first
flow closes that gap.

---

## 2. UrSafe ("Ursafety", Sbor Networks, US ~2017)

### What it does

Positioned as a "personal safety OS" — lots of features, free tier
supported by the paid 24/7 dispatcher.

### How it actually works

- **Safe Walk**: identical to bSafe's Follow Me. Pick contact, pick ETA,
  timer counts down. Expiry → SOS to the chosen contact.
- **Hands-Free Voice SOS**: phrase detection ("UrSafe help", "Call 911").
  Same battery + background-process issues as bSafe.
- **Check-In (the interesting one)**: you set a "check-in window" — say,
  30 min. The app monitors your motion + GPS for the whole window. If
  your motion signature goes flat (you stop moving) for >X minutes,
  it pings you. If you don't dismiss the ping within 60 s, it auto-
  dispatches SOS. This is **motion-triggered** check-in, not
  time-triggered.
- **Ghost Mode**: lets you appear offline in the app's social/circle
  features while still being locatable by your primary emergency
  contacts. Mostly used to dodge "why aren't you online" judgment
  from friends; the primary contact still sees you.
- **24/7 Live Dispatch (paid)**: trained operator receives your SOS,
  talks to you, decides whether to call 911, dispatches your contacts.
  This is the actual product UrSafe sells — the app is the funnel.

### Design philosophy

UrSafe is **professional-dispatcher-first**. The app is a way to
generate calls into their dispatcher center. Every feature has an
"UrSafe will handle this for you" angle.

### Where Tapguard differs

| | UrSafe | Tapguard |
|---|---|---|
| Check-in model | Motion-flatness (passive) | User-picked future time (active) |
| Dispatch | 24/7 paid operator | User's chosen contact directly |
| Ghost Mode | Yes | Not implemented (Tier 1.B) |
| Free-tier SOS | To contacts only | To contacts only |

Tapguard's **time-based check-in** (the new Scheduled Check-in feature)
is a deliberate alternative to UrSafe's motion-flatness check-in.
Reasons:

1. Motion-flatness triggers on **boredom** — sitting in a long meeting,
   sleeping on a train, waiting at the DMV. False-positive rate is
   very high in any urban professional's day.
2. A future-time ping is **explicit**. "I want to be alive at 9 PM" is
   not the same signal as "I've been sitting still for 25 minutes".
3. No always-on accelerometer drain. The Scheduled Check-in ping
   is a one-shot alarm — the rest of the day the sensors are off.

The trade-off: time-based check-in won't catch "user fell and is
unconscious" — that's Tier 2.6 Fall Detection in Tapguard, which
covers the motion-flat case differently.

---

## 3. Noonlight (US, ~2014)

### What it does

US-only safety app that **integrates directly with 911 dispatch**
(text-to-911). The app's USP is "we'll actually call the cops for you,
not just your friends".

### How it actually works

- **Trigger → Hold → Release → Cancel or 911**: you press and HOLD the
  big button. A 10-second countdown begins. While you're holding, you
  can release to cancel. If you don't release, OR if you release and
  tap "Send to 911", the app texts your GPS coordinates to the local
  911 dispatch center.
- **No contacts list, no sharing with friends** by default. The
  dispatch center IS the recipient. They call your phone, verify
  intent, and dispatch.
- **Wearable integration**: Apple Watch, Wear OS, Galaxy Watch. The
  watch face has the same hold-to-cancel button.
- **Smart-home integration**: Alexa, Google Home — "Alexa, tell Noonlight
  to send help".

### Design philosophy

Noonlight is **911-replacement**. No middleman friends, no broadcast
groups, no "ghost mode" social features. Just a very polished
"hold-to-die, or release-to-cancel" button.

### Where Tapguard differs

| | Noonlight | Tapguard |
|---|---|---|
| Recipient | 911 dispatch center | User's chosen contact |
| Trigger mechanic | Hold-and-release (cancel) | Tap (cancel = 30 s grace) |
| 911 integration | Direct text-to-911 | Indirect — user contacts 911 themselves |
| Wearable | Apple Watch, Wear OS, Galaxy Watch | None (Android phone only) |
| Region | US-only | 8 countries (helpline coverage) |

The **hold-and-release** mechanic is interesting and worth studying:

- It requires **intentional commitment**. You can't accidentally
  press-and-hold for 10 seconds.
- The cancel window is built into the trigger itself, not a separate
  grace screen.

But it conflicts with the [[feedback-no-accidental-trigger-sos]] veto —
the hold-and-release pattern is intentionally hard to fire, but
Noonlight is the only major competitor that does this. bSafe,
UrSafe, Life360, 112 India all use single-tap triggers. Tapguard
sits closer to the majority camp (single-tap SOS button) with the
**post-trigger grace window** as the safety net, instead of
pre-trigger friction.

The **no-contacts** model is the bigger divergence. Tapguard assumes
the user has built a personal contact network. Noonlight assumes the
user wants a stranger-with-badge. Different threat models:
- Noonlight: stranger danger → call the cops.
- Tapguard: isolated / late-night commute → friend who knows where
  you should be.

---

## 4. Life360 (US, ~2008)

### What it does

Family-locator app that pivoted to safety. The de facto app for
"where's my teenager" in the US. Massive install base (60M+).

### How it actually works

- **Circles**: invite family members. Each circle has its own location-
  sharing policy. The free tier is a single circle of up to 6 members.
- **Place Alerts**: you set a "place" (home, school, work). The app
  detects when a circle member arrives/leaves and pings everyone else.
- **Crash Detection**: accelerometer + GPS fusion, detects high-G events,
  auto-fires SOS to circle members + (paid) 911 dispatch.
- **Walk With Me** (newer): pick a member, set a destination + ETA. The
  member tracks your route in real time. If you go off-route or don't
  arrive, **a notification goes to the member**, not an SOS.
- **SOS**: paid tier only. Free tier users see the SOS button but
  tapping it prompts an upgrade.

### Design philosophy

Life360 is **family-loop-first**. It's built for the parent calling
the kid, not the kid calling 911. The unit of safety is the **circle**,
not the individual.

### Where Tapguard differs

| | Life360 | Tapguard |
|---|---|---|
| Unit of safety | Circle (multi-member) | Individual session |
| SOS on free tier | No (upsell) | Yes |
| Place alerts | Yes (core feature) | Not implemented (Tier 1.B) |
| Walk With Me | Route-tracked + notification on miss | Timer + prompt + grace |
| Background location | Always on for circle members | Only during active sessions |

The **route-tracked Walk With Me** in Life360 is genuinely better UX
than Tapguard's timer model in one case: if the user is **attacked and
detoured**, route deviation detection catches it before the timer
expires. Tapguard's prompt fires at the timer zero, regardless of route.

This is a **known gap**. The trade-off: route deviation needs
always-on GPS for the whole session, which:
1. Drains battery (especially on multi-hour sessions).
2. Requires a maps SDK integration (we have `flutter_map` but no
   geofence-deviation logic).
3. Is genuinely creepier — a "trusted contact" can see your route in
   real time, not just your location at trigger time.

The Tapguard philosophy is "alert when overdue, not surveilled all
the time". The route-tracking model would require a separate
**opt-in** flow with a louder consent screen.

The **place-alert** feature is the single biggest feature gap. None
of the other competitors do it as cleanly as Life360. Tier 1.B on
our roadmap.

---

## 5. 112 India (Government of India, ~2017)

### What it does

India's official single-button emergency response app, operated by
the Ministry of Home Affairs. Free, ad-free, no paid tier.

### How it actually works

- **Single panic button**: press and hold. Sends your GPS + profile to:
  1. The 112 dispatch center (state police control room).
  2. Up to 5 emergency contacts you've pre-registered.
  3. The nearest police station (auto-resolved from your district).
- **Trip Monitoring**: you set start + destination + a contact. While
  the trip is active, the contact sees your GPS in real time. If you
  don't tap "I arrived safely" within a window after arrival time,
  the contact gets a "didn't arrive" alert (no SOS, just a notification).
- **Women's safety mode**: tap the button 3 times rapidly to send an
  SOS with a **silent** profile — no audible alarm, the screen looks
  like a normal app home.
- **Regional language support**: 12 Indian languages including Hindi,
  Tamil, Telugu, Bengali, Marathi. UI is localized end-to-end.

### Design philosophy

112 India is **government-public-service-first**. No monetization, no
subscription tiers, no upsells. Trade-off: it's also barely updated —
the app has had the same UX for 5+ years. Some screens still feel
like 2018 Android.

### Where Tapguard differs

| | 112 India | Tapguard |
|---|---|---|
| Distribution | Government / state police | Play Store |
| SOS recipient | 112 + 5 contacts + nearest police station | User's chosen contact |
| 3-tap silent mode | Yes (women's safety) | No (vetoed per [[feedback-no-accidental-trigger-sos]]) |
| Trip monitoring | Yes, contact-only | No (Tier 1.B candidate) |
| i18n | 12 Indian languages | English-only today |

The **silent 3-tap trigger** is the standout feature. It solves a real
problem — in a dangerous situation, the screen UI should look
innocuous. Tapguard's answer to this is different:

- The **discreet trigger (5× vol-down)** is an analog of the silent
  trigger — fires SOS without anything visible on screen.
- The **fake call** feature is the inverse — creates a fake UI to
  distract an aggressor.

The 3-tap-on-screen silent pattern specifically is what the
[[feedback-no-accidental-trigger-sos]] memory vetoes ("don't propose
raw button-combination SOS paths"). 5× volume-down is also a button
combo, but it's **off-screen**, which feels less accident-prone in
practice (volume buttons are physical, you know when you pressed
them; screen taps can be phantom).

---

## What Tapguard's design philosophy actually says

Putting the five competitors side by side reveals the real choices
Tapguard is making:

### 1. Recipient model

- **Broadcast**: bSafe, 112 India. "Tell everyone, let them figure
  it out."
- **Professional**: Noonlight, UrSafe (paid). "A stranger handles it."
- **Single contact**: Tapguard. "You picked ONE person. They're it."
- **Circle**: Life360. "Your family handles it."

Tapguard's single-contact model is the **least common denominator** of
the choice — it assumes the user has at least one person they trust
enough to call, but doesn't require a family subscription or a paid
dispatcher.

### 2. Trigger model

- **Single tap**: bSafe, UrSafe, 112 India, Tapguard (SOS button).
  Easy to fire. Risk of accidental trigger → mitigated by grace
  window in Tapguard.
- **Hold-and-release**: Noonlight. Hard to fire accidentally.
  Inverts the safety problem — easy to cancel, hard to send.
- **Always-on voice**: bSafe, UrSafe. Hard to fire by accident
  (wake word). High battery cost, ambient-listening privacy concerns.
- **Discreet physical**: Tapguard (5× vol-down). Off-screen, won't
  show up on screen, opt-in only.

### 3. Timer expiry behavior

- **Fire instantly**: bSafe, UrSafe, Life360 (notification only),
  112 India (trip monitor). No grace — by design, on the theory that
  "if the user is in trouble, why delay?".
- **Prompt first**: Tapguard. 30-second "Are you OK?" window with
  explicit confirm-or-fire path. Deliberate friction.

The **prompt-first** model is unique to Tapguard in this comparison.
The argument for it:

1. Timer expiry ≠ user is in trouble. Plenty of false positives
   (forgot the phone, ran late, lost track of time).
2. Auto-SOS to a contact is a **high-trust event** — that contact
   is about to call you, possibly call 911 on your behalf, possibly
   drive to your last-known location.
3. Giving the user 30 s to confirm **doesn't cost the user who IS
   in trouble** — they can tap "Alert now" in the prompt and SOS
   fires faster than the grace window would have ended.

### 4. Check-in model

- **Motion-flatness**: UrSafe. Passive, ambient. False-positive heavy.
- **Future-time**: Tapguard (new Scheduled Check-in). Active, explicit.
  No false positives, no battery drain.
- **Route-deviation**: Life360. Active but heavy (always-on GPS).
  Best signal-to-noise for "in trouble" but worst for privacy.
- **None**: bSafe, Noonlight, 112 India.

### 5. Paid tier

- **Required for SOS**: Life360, Noonlight.
- **Optional dispatcher**: UrSafe, bSafe.
- **No paid tier**: Tapguard, 112 India.

Tapguard's no-subscription stance is deliberate. Recurring fees
exclude the demographic most likely to actually need the app
(teenagers, gig workers, elderly on fixed incomes).

---

## What Tapguard should NOT copy from competitors

1. **bSafe's broadcast model** — recipient list should be the user's
   choice per session, not the whole contact list.
2. **UrSafe's motion-flatness check-in** — false-positive rate is
   brutal. Fall Detection (Tier 2.6) already covers the case where
   "user stopped moving" means "user fell".
3. **Noonlight's hold-and-release** — conflicts with the
   [[feedback-no-accidental-trigger-sos]] veto. Our grace window is
   the post-trigger friction instead.
4. **Life360's always-on circle GPS** — battery + privacy cost is
   too high for Tapguard's positioning.

## What Tapguard SHOULD consider copying

1. **Noonlight's text-to-911 integration** — US-only, but a v2 idea
   for markets where text-to-911 is supported.
2. **112 India's silent-mode design language** — the screen should
   look innocuous during SOS. The active screen today is bright red;
   a "looks like the home screen, but tapping the corner triggers
   SOS" mode would be a v3 ask.
3. **Life360's place alerts** — Tier 1.B candidate. Not on this PR's
   scope.
4. **Noonlight's wearable parity** — Wear OS face app would unlock
   the "tap from your wrist" use case. Out of scope today.
5. **112 India's i18n coverage** — for any non-English market entry
   (India specifically), regional-language UI is table stakes.

---

## Summary

Tapguard sits in a deliberate niche: **single-device, single-contact,
free, prompt-first, offline-safe**. It loses to competitors that
monetize via paid dispatchers (Noonlight, UrSafe) and to apps that
own the family-circle use case (Life360). It wins on:

- **Grace window** before any auto-SOS (unique in this set).
- **Offline SMS via outbox** (most competitors assume connectivity).
- **Scheduled future-time check-in** (UrSafe's motion model is the
  only peer, and it's worse).
- **No subscription tier** (only 112 India matches).

That's the story for the Play Store listing copy and the marketing
narrative. Use the per-competitor deep dives above when arguing for
or against scope on Tier 1.B features.

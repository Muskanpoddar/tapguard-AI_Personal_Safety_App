class AppStrings {
  AppStrings._();

  // ── App ───────────────────────────────────────────────────────────────────
  static const String appName       = 'TapGuard';
  static const String appTagline    = 'Safety at your fingertips';
  static const String appVersion    = 'TapGuard V2.4.1 (Privacy Build)';

  // ── Splash ────────────────────────────────────────────────────────────────
  static const String privacyFocused = 'PRIVACY-FOCUSED SHARING';

  // ── Onboarding ────────────────────────────────────────────────────────────
  static const String onboardingSkip = 'Skip';
  static const String onboarding1Title = 'NFC Pairing';
  static const String onboarding1Body =
      'Securely pair with your trusted contact instantly via NFC. '
      'Just tap your phones together to establish a private, '
      'bi-directional location sharing link.';

  static const String onboarding2Title = 'Bi-directional Sharing';
  static const String onboarding2Body =
      'Keep an eye on each other with real-time, mutual location '
      'updates. Tap your phones to start a secure, two-way safety session.';
  static const String onboarding2Badge = 'END SESSION AT ANY TIME';

  static const String onboarding3Title = 'Privacy First';
  static const String onboarding3Body =
      'You control when and for how long you share. No continuous '
      'tracking, no hidden data collection. Safety on your terms.';
  static const String onboarding3Feature1 = 'Auto-expires after sharing period';
  static const String onboarding3Feature2 = 'NFC-enabled bi-directional link';

  static const String startPairing   = 'Start Pairing';
  static const String continueBtn    = 'Continue';
  static const String skipForNow     = 'Skip for now';
  static const String howDoesItWork  = 'How does it work?';
  static const String getStarted     = 'Get Started';
  static const String endToEndEncrypted = 'END-TO-END ENCRYPTED';

  // ── Auth ──────────────────────────────────────────────────────────────────
  static const String welcomeTitle   = 'Welcome to TapGuard';
  static const String welcomeBody    =
      'Your safety is our priority. Enter your email to get started.';
  static const String emailAddress   = 'Email Address';
  static const String emailPlaceholder = 'you@gmail.com';
  static const String enterEmailBody =
      'Enter your email address and we\'ll send a verification code instantly.';
  static const String phoneNumber    = 'Phone Number';
  static const String phonePlaceholder = '+1 000-000-0000';
  static const String sendOtp        = 'Send OTP';
  static const String nfcEnabledPrivacy = 'NFC ENABLED PRIVACY';
  static const String privacyPolicy  = 'Privacy Policy';
  static const String termsOfService = 'Terms of Service';
  static const String locationEncrypted =
      'Your location data is encrypted and only shared with your trusted contacts during active sessions.';

  static const String verifyOtp      = 'Verify OTP';
  static const String otpSentTo      = 'Code sent to ';
  static const String resendOtp      = 'Resend OTP';
  static const String verifyBtn      = 'Verify & Continue';
  static const String verifyEmailBody = 'We sent a 6-digit code to';

  static const String setupProfile   = 'Setup Your Profile';
  static const String setupProfileBody =
      'This helps your trusted contacts identify you instantly.';
  static const String yourName       = 'Your Name';
  static const String yourNameHint   = 'e.g. Sarah Jenkins';
  static const String signedInAs     = 'Signed in as';
  static const String phoneLaterHint =
      'You can add your phone number later from your profile '
      '(required for SOS SMS alerts).';
  static const String saveProfile    = 'Save & Continue';

  // ── Account / Profile (in-app) ───────────────────────────────────────────
  static const String account        = 'Account';
  static const String editProfile    = 'Edit Profile';
  static const String saveChanges    = 'Save Changes';
  static const String accountSection = 'ACCOUNT';
  static const String appSection     = 'APP';
  static const String logoutConfirmTitle = 'Log out?';
  static const String logoutConfirmBody =
      'You will need to verify your email again to sign back in.';
  static const String addContact     = 'Add Trusted Contact';
  static const String contactName    = 'Full Name';
  static const String contactEmail   = 'Email';
  static const String contactPhone   = 'Phone (for SOS SMS)';
  static const String primaryContact = 'Primary Emergency Contact';
  static const String notifyFirst    =
      'Notify this contact first in emergencies';
  static const String priorityLevel  = 'Priority Level';
  static const String priorityHint   =
      'Priority 1 is notified first in SOS emergencies';
  static const String priorityHigh   = 'High';
  static const String priorityMedium = 'Medium';
  static const String priorityLow    = 'Low';
  static const String noContactsYet  = 'No Trusted Contacts Yet';
  static const String noContactsBody =
      'Add trusted contacts to enable location\n'
      'sharing and emergency notifications';
  static const String removeContactTitle = 'Remove Contact?';
  static const String removeContactBodyPrefix = 'Are you sure you want to remove';
  static const String removeContactBodySuffix = '?';
  static const String remove         = 'Remove';
  static const String contactRemoved = 'Contact removed successfully';
  static const String contactAdded   = 'added';
  static const String contactSetEmergency = 'is now your primary emergency contact';
  static const String contactUnsetEmergency =
      'is no longer your primary emergency contact';
  static const String profileUpdated = 'Profile updated successfully';
  static const String pleaseEnterName = 'Please enter a name';
  static const String pleaseFillAll  = 'Please fill all fields';
  static const String pleaseEnterEmail = 'Please enter a valid email';
  static const String pleaseEnterPhone = 'Please enter a phone number';
  static const String editContactSoon = 'Edit functionality coming soon';

  // ── Home ──────────────────────────────────────────────────────────────────
  static const String systemReady    = 'SYSTEM READY';
  static const String startNfcPairing = 'Start NFC Pairing';
  static const String holdPhoneNear  =
      'Hold your phone near a trusted friend\'s to instantly share location.';
  static const String tapToPair      = 'Tap to Pair';
  static const String safetyMap      = 'Safety Map';
  static const String liveView       = 'Live view';
  static const String safeTimer      = 'Safe Timer';
  static const String comingHome     = 'Coming home';
  static const String trustedContacts = 'Trusted Contacts';
  static const String seeAll         = 'See All';
  static const String activeNow      = '● Active Now';
  static const String endToEndSharing = 'END-TO-END ENCRYPTED SHARING';

  // ── NFC Pairing ───────────────────────────────────────────────────────────
  static const String connectWithFriend = 'Connect with a Friend';
  static const String bringPhones    = 'Bring phones close to pair';
  static const String bringPhonesBody =
      'To start bi-directional sharing, tap the backs of your phones together.';
  static const String locationEncryptedPrivate = 'Your location is encrypted & private';
  static const String e2eNote =
      'TapGuard uses end-to-end encryption. Only this contact will be able to see your live location during an active session.';
  static const String cancel         = 'Cancel';
  static const String searching      = 'Searching…';
  static const String connected      = 'Connected';
  static const String pairingSuccess = 'Pairing successful';
  static const String startLocationSharing = 'Start Location Sharing?';

  // ── Active Session ────────────────────────────────────────────────────────
  static const String activeSession  = 'Active Session';
  static const String connectedTo    = 'Connected to ';
  static const String remaining      = 'REMAINING';
  static const String liveNfcSharing = 'LIVE NFC SHARING ACTIVE';
  static const String iAmSafe        = 'I am Safe';
  static const String confirmsStatus = 'Confirms status & resets timer';
  static const String endSession     = 'End Session';
  static const String stopSharing    = 'Stop sharing your location';
  static const String locationEncryptedVisible =
      'Your location is currently encrypted and visible only to your trusted contact.';

  // ── Map ───────────────────────────────────────────────────────────────────
  static const String liveTracking   = '● LIVE TRACKING';
  static const String arrivingIn     = 'Arriving in ';
  static const String headingTo      = 'Heading to: ';
  static const String yourDevice     = 'YOUR DEVICE';
  static const String milesLeft      = ' miles left';
  static const String checkIn        = 'Check-in';

  // ── SOS ───────────────────────────────────────────────────────────────────
  static const String sosActive      = 'SOS ACTIVE';
  static const String alertingContacts =
      'Alerting Trusted Contacts & Local Authorities';
  static const String seconds        = 'SECONDS';
  static const String liveLocationSharing = 'Live Location Sharing';
  static const String nfcGpsActive   = 'NFC & GPS active for 5 contacts';
  static const String live           = 'LIVE';
  static const String emergencyDispatch = 'Emergency Dispatch';
  static const String connectingStation = 'Connecting to nearest station...';
  static const String cancelSos      = 'CANCEL SOS';
  static const String holdToCancel   = 'HOLD TO CANCEL IF THIS WAS A MISTAKE';

  // ── Geofence ──────────────────────────────────────────────────────────────
  static const String setupSafeZone  = 'Setup Safe Zone';
  static const String searchAddress  = 'Search for address or place';
  static const String currentSetup   = 'CURRENT SETUP';
  static const String homeSafeZone   = 'Home Safe Zone';
  static const String adjustRadius   = 'Adjust Radius';
  static const String radiusRange    = '100m - 2km';
  static const String notifyEntered  = 'Notify when entered';
  static const String alertArrival   = 'Alert contacts on arrival';
  static const String notifyExited   = 'Notify when exited';
  static const String alertDeparture = 'Alert contacts on departure';
  static const String e2eLocationData = 'END-TO-END ENCRYPTED LOCATION DATA';
  static const String saveSafeZone   = 'Save Safe Zone';

  // ── Profile / Circle ─────────────────────────────────────────────────────
  static const String myCircle       = 'My Circle';
  static const String circleSubtitle = 'Trusted contacts who receive alerts';
  static const String idVerified     = 'ID Verified';
  static const String myQR           = 'My QR';
  static const String manage         = 'Manage';
  static const String pairNfc        = 'Pair NFC';
  static const String resend         = 'Resend';
  static const String invitePending  = 'Invite Pending...';
  static const String addTrustedContact = 'Add Trusted Contact';
  static const String proTip         = 'Pro Tip';
  static const String proTipBody     =
      'Pair contacts via NFC to enable "Instant Check-in" when you\'re near '
      'their device. Tap the back of your phones together.';

  // ── Privacy & Permissions ────────────────────────────────────────────────
  static const String privacyPermissions = 'Privacy & Permissions';
  static const String yourSafetyPrivacy = 'Your Safety, Your Privacy';
  static const String privacyBody    =
      'TapGuard is built with a privacy-first approach. We only access the data necessary to protect you in an emergency.';
  static const String coreSafetyFeatures = 'CORE SAFETY FEATURES';
  static const String shakeDetection = 'Shake Detection';
  static const String shakeBody      =
      'Detects sudden, violent movements to automatically trigger an SOS alert if you can\'t reach your phone.';
  static const String locationSharing = 'Location Sharing';
  static const String locationBody   =
      'Allows emergency contacts and responders to find your exact coordinates when an alarm is active.';
  static const String nfcVisibility  = 'NFC Visibility';
  static const String nfcBody        =
      'Required to pair with TapGuard wearable accessories and smart jewellery via a simple tap.';
  static const String microphoneAccess = 'Microphone Access';
  static const String microphoneBody =
      'Used only for "Voice Trigger" mode. Listens for your specific distress keywords when you feel unsafe.';
  // Phase 7 — explicit voice-trigger opt-in label and a stand-alone
  // description for the Safety Status "LISTENING" indicator.
  static const String voiceTrigger = 'Voice Trigger';
  static const String voiceTriggerBody =
      'Say "help", "stop", or "danger" to instantly trigger SOS';
  static const String voiceListening = 'LISTENING';
  // Custom voice keyword — free-form typed word the user wants
  // to use as a personal safety trigger. They type whatever they
  // want, then enroll by speaking it 3 times so audio detection
  // can recognise it.
  static const String customKeywordBody =
      'Type any word you want — your own personal safety '
      'trigger. After typing, tap "Enroll your voice" and say '
      'it 3 times so audio detection can recognise you saying it.';
  static String customKeywordSaved(String word) =>
      'Custom keyword set to "$word" — speak it clearly to trigger SOS';
  // Tier 1.2 — Discreet Additional Triggers
  static const String discreetTriggers = 'Discreet Triggers';
  static const String discreetTriggersBody =
      'Press volume-down 5 times within 3 seconds to trigger SOS — works even from the lock screen.';
  static const String dataPolicyNote =
      'All data is end-to-end encrypted. We never sell your personal information to third parties.';
  static const String viewPrivacyPolicy = 'View Privacy Policy';
  static const String saveAndContinue = 'Save & Continue';

  // ── Settings ──────────────────────────────────────────────────────────────
  static const String settings       = 'Settings';
  static const String safetyEmergency = 'SAFETY & EMERGENCY';
  static const String emergencySmsTemplate = 'Emergency SMS Template';
  static const String smsDraft       = '"I\'m in danger, please check..."';
  static const String appPreferences = 'APP PREFERENCES';
  static const String notifications  = 'Notifications';
  static const String darkMode       = 'Dark Mode';
  static const String helpSupport    = 'Help & Support';
  static const String logout         = 'Logout';

  // ── History ───────────────────────────────────────────────────────────────
  static const String sessionHistory = 'Session History';
  static const String normal         = 'Normal';
  static const String sosTriggered   = 'SOS Triggered';

  // ── Fake Call (Tier 1.3) ──────────────────────────────────────────────────
  // Escape-tool feature: schedule a fake incoming call to use as an
  // excuse to leave an uncomfortable situation. Mirrors the bSafe /
  // UrSafe "Fake Call" flag-ship feature (their most-shared screenshot).
  static const String fakeCall         = 'Fake Call';
  static const String fakeCallSub      =
      'Schedule a fake incoming call. Use it as a graceful way to exit any situation.';
  static const String fakeCallPickDelay = 'Call in';
  static const String fakeCallPickCaller = 'Caller name';
  static const String fakeCallCallerHint = 'e.g. Mom, Boss';
  static const String fakeCallSchedule  = 'Schedule call';
  static const String fakeCallScheduled = 'Call scheduled';
  static const String fakeCallIn       = 'Call in';
  static const String fakeCallCancel   = 'Cancel call';
  static const String fakeCallRinging  = 'Incoming call…';
  static const String fakeCallAccept   = 'Accept';
  static const String fakeCallDecline  = 'Decline';
  static const String fakeCallInCall   = 'In call';
  static const String fakeCallEnd      = 'End call';
  static const String fakeCallDefaultCaller = 'Mom';
  static const String fakeCallDelay30s  = '30 seconds';
  static const String fakeCallDelay1m   = '1 minute';
  static const String fakeCallDelay5m   = '5 minutes';
  static const String fakeCallDelayCustom = 'Custom';

  // ── Emergency Help (Tier 1.A) ────────────────────────────────────────────
  // Country-specific quick-dial helplines + nearest police / hospital /
  // pharmacy lookup. Surfaces the universal emergency numbers (112 / 911 /
  // 999 / 000) one tap away, plus OSM-sourced nearby places with phone
  // numbers so the user can call the nearest station without leaving the
  // active SOS flow.
  static const String emergencyHelp      = 'Emergency Help';
  static const String emergencyHelpSub   =
      'Quick-dial helplines and nearest police, hospital, or pharmacy.';
  static const String emergencyHelpCta   = 'Open Emergency Help';
  static const String nearestHelpCta     = 'Nearest Help';
  static const String yourLocation       = 'Your location';
  static const String locatingYou        = 'Locating you…';
  static const String tapRefreshForLocation =
      'Tap refresh to detect your location.';
  static const String accuracyMeters     = 'Accuracy';
  static const String quickDialHelplines = 'Quick-dial helplines';
  static const String nearestServices    = 'Nearest services';
  static const String callNow           = 'CALL NOW';
  static const String call              = 'CALL';
  static const String maps              = 'MAPS';
  static const String filterAll         = 'All';
  static const String filterPolice      = 'Police';
  static const String filterHospitals   = 'Hospitals';
  static const String filterPharmacy    = 'Pharmacy';
  static const String changeCountry     = 'Change country';
  static const String refreshLocation   = 'Refresh';
  static const String basedOnLocation   = 'Based on your location';
  static const String updatedAgo        = 'Updated';
  static const String justNow           = 'just now';
  static const String minutesAgo        = 'm ago';
  static const String hoursAgo          = 'h ago';
  static const String findingNearest    = 'Finding nearest services…';
  static const String noNearbyServices  = 'No nearby services found';
  static const String noNearbyHint       = 'Try a wider area or change the filter.';
  static const String permissionDenied  =
      'Location permission denied. Tap to grant access.';
  static const String permissionDeniedForever =
      'Location permission permanently denied. Open Settings → Apps → TapGuard → Permissions.';
  static const String locationOff       =
      'Location services are off. Enable GPS to find nearest help.';
  static const String tryAgain          = 'Try again';
  static const String noDialer          = 'No dialer app available on this device.';
  static const String couldNotCall       = 'Could not place call';
  static const String couldNotOpenMaps  = 'Could not open maps.';
  static const String noMapsApp         = 'No maps app available.';

  // ── General ───────────────────────────────────────────────────────────────
  static const String ok             = 'OK';
  static const String confirm        = 'Confirm';
  static const String save           = 'Save';
  static const String back           = 'Back';
  static const String next           = 'Next';
  static const String skip           = 'Skip';
  static const String loading        = 'Loading...';
  static const String error          = 'Something went wrong';
  static const String retry          = 'Retry';
  static const String noInternet     = 'No internet connection';

  // Offline SOS fallback (Tier 1 roadmap).
  // Surfaces in the SOS screen above the big red button. Each
  // string includes the "{count}" placeholder where the count
  // of queued dispatches is substituted at render time.
  static const String connectivityBannerOnline =
      'Online · SMS + push will be sent';
  static const String connectivityBannerCellular =
      'Cellular only · SMS will send · push queued ({count})';
  static const String connectivityBannerOffline =
      'Offline · SMS best-effort · push queued ({count})';
  static const String dispatchQueuedPill =
      '{count} dispatch{plural} queued';
  static const String dispatchQueuedTapHint =
      'Tap to manage';
  static const String dispatchQueuedRetryNow = 'Retry now';
  static const String dispatchQueuedDiscard = 'Discard';
  static const String dispatchQueuedDiscardAll = 'Discard all';
  static const String dispatchQueuedEmpty =
      'No queued dispatches';
  static const String dispatchQueuedModalTitle = 'Queued dispatches';
  static const String dispatchQueuedModalSubtitle =
      'These will retry automatically when your device is back '
      'online. You can also retry now or discard.';
  static const String offlineSosPrivacyTitle = 'Offline fallback';
  static const String offlineSosPrivacyBody =
      'When you have signal but no internet (poor 3G, basement, '
      'airplane mode later), Tapguard still sends SMS to your '
      'trusted contacts and queues push notifications to retry '
      'once you\'re back online. Always on — no toggle required.';

  // ── Safety Timer (replaces Walk With Me; adds Scheduled Check-in) ──────
  // The Safety Timer screen has two tabs:
  //   * Live Timer — pick a duration (1 min – 8 h). Counts down;
  //     at 0 a "Are you OK?" prompt appears with a 30 s grace.
  //     No response → SOS to the chosen contact.
  //   * Scheduled Check-in — pick a future time. A local notification
  //     fires at that time even when the app is backgrounded; tapping
  //     it opens the same prompt flow.
  static const String safetyTimer = 'Safety Timer';
  static const String safetyTimerSub =
      'Set a check-in or timer. We\'ll alert your contact if you don\'t confirm.';
  static const String safetyTimerLiveTab = 'Live Timer';
  static const String safetyTimerScheduledTab = 'Scheduled Check-in';
  static const String safetyTimerStart = 'Start timer';
  static const String safetyTimerSchedule = 'Schedule check-in';
  static const String safetyTimerRunning = 'Safety timer running';
  static const String safetyTimerRunningScheduled = 'Scheduled check-in';
  static const String safetyTimerRunningSub =
      'If you don\'t confirm at the end, your trusted contact will be alerted automatically.';
  static const String safetyTimerRunningSubScheduled =
      'You\'ll be asked to confirm at this time. Tap "I\'m OK" within the grace window.';
  // Live Timer duration picker (1 min – 8 hours).
  static const String safetyTimerPickDuration = 'How long?';
  static const String safetyTimerPreset5 = '5 min';
  static const String safetyTimerPreset15 = '15 min';
  static const String safetyTimerPreset30 = '30 min';
  static const String safetyTimerPreset60 = '1 hour';
  static const String safetyTimerPreset2h = '2 hours';
  static const String safetyTimerPresetCustom = 'Custom';
  static const String safetyTimerTooShort = 'Pick at least 1 minute.';
  static const String safetyTimerTooLong = 'Pick no more than 8 hours.';
  static const String safetyTimerPickContact = 'Who should we alert?';

  // Scheduled Check-in time picker (5 min – 7 days).
  static const String scheduledAt = 'Check in at';
  static const String scheduledPickTime = 'Pick a time';
  static const String scheduledPreset1h = '1 hour from now';
  static const String scheduledPreset9am = 'Tomorrow 9 AM';
  static const String scheduledPresetCustom = 'Custom time';
  static const String scheduledTooSoon = 'Pick at least 5 minutes in the future.';
  static const String scheduledTooFar = 'Pick within the next 7 days.';
  static const String scheduledGrace = 'Grace window after ping';
  static const String scheduledGrace15 = '15 seconds';
  static const String scheduledGrace30 = '30 seconds';
  static const String scheduledGrace60 = '1 minute';
  static const String scheduledConfirmToastPrefix = 'Check-in set for ';
  static const String scheduledDisabledHint =
      'Enable Scheduled Check-in in Privacy & Permissions.';

  // Prompt-phase copy (new for Safety Timer).
  // Replaces the previous "fire SOS instantly" behaviour with a
  // 30-second "Are you OK?" confirmation window.
  static const String promptAreYouOk = 'Are you OK?';
  static const String promptAreYouOkSub =
      'Tap below to confirm you\'re safe. We\'ll alert your contact otherwise.';
  static const String promptImOk = 'I\'m OK';
  static const String promptAlertNow = 'Alert my contacts now';
  static const String promptCancelSilent = 'Cancel without notifying';
  static const String promptAutoSosInPrefix = 'Auto-SOS in ';
  static const String promptContactsNotified = 'Contacts notified';
  static const String promptWalkSafeTitle = 'You\'re safe';
  static const String promptWalkSafeBody =
      'Your trusted contact has been notified that you\'re safe.';

  // Shared between Live Timer + Scheduled Check-in tabs. Names
  // kept from the original Walk With Me screen so the safety-timer
  // setup/active code reads naturally; copy was rewritten to
  // match the new "Safety Timer" feature name.
  static const String safetyTimerNote = 'Short note (optional)';
  static const String safetyTimerNoteHint =
      'e.g. Walking from library, back by 10pm';
  static const String safetyTimerNoContacts =
      'Add a trusted contact first to start a Safety Timer.';
  // Buttons on the active screen.
  static const String iArrivedSafely = 'I\'m OK — end timer';
  static const String walkEndSession = 'Cancel timer';
}
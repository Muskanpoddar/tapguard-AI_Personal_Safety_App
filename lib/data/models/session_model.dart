// lib/data/models/session_model.dart
class SessionModel {
  final String sessionId;

  // Sender (Phone A - has app)
  final String ownerUid;
  final String ownerPhone;
  final String ownerName;
  final double ownerLat;
  final double ownerLng;
  final double ownerAccuracy;

  // Receiver (Phone B - browser or app)
  final String?   receiverUid;
  final String?   receiverName;
  final double?   receiverLat;
  final double?   receiverLng;
  final double?   receiverAccuracy;
  final bool      receiverJoined;
  final DateTime? receiverJoinedAt;

  // Lifecycle — contact-shared sessions go through `pending` →
  // `active`. QR/NFC pairings and SOS-triggered sessions are created
  // directly in `active`. `ended` is the terminal state.
  //
  // For backward compatibility with sessions written before this
  // field existed, `fromMap` defaults to `active`.
  final String   state;

  // Session kind discriminator:
  //   * 'walk'   — Walk With Me safety timer (see walk_with_me/).
  //                Carries walkExpiresAt + walkConfirmedSafe. Receives
  //                SMS-free invitation. Auto-dispatches SOS at expiry
  //                if the user did not confirm "I arrived safely".
  //   * null/any other value — legacy live-session sharing (no
  //     expiry contract; recipient must accept).
  //
  // For backward compatibility, fromMap defaults to `live`.
  final String?  kind;

  // Walk With Me fields (only meaningful when kind == 'walk').
  // wall-clock deadline by which the user must confirm safe.
  final DateTime? walkExpiresAt;
  // Set true the moment the user taps "I arrived safely" so the
  // auto-SOS at expiry knows to skip.
  final bool     walkConfirmedSafe;
  // Optional short note ("walking from library, ETA 5 min").
  final String?  walkNote;
  // Sub-mode discriminator for kind == 'walk' (Safety Timer):
  //   * 'timer'     — Live Timer (countdown from now + duration).
  //   * 'scheduled' — Scheduled Check-in (countdown to a future
  //                    user-picked wall-clock time; the active
  //                    screen jumps straight to the prompt phase
  //                    once the time has passed).
  // null/other for legacy walk sessions or fall-mode reuse.
  final String?  walkMode;
  // User-picked future fire time (only meaningful for walkMode ==
  // 'scheduled'). Same value as walkExpiresAt in that case; kept
  // separate so display code can distinguish "you have 12 minutes
  // left" vs "scheduled to fire at 9 PM tomorrow".
  final DateTime? walkScheduledFor;
  // Grace window after walkExpiresAt before SOS fires (seconds).
  // Defaults to 30. Used by the active screen to render the
  // "Are you OK?" prompt countdown.
  final int?     walkGraceSeconds;

  // Metadata
  final DateTime createdAt;
  final DateTime updatedAt;
  final bool     isActive;
  final String   shareUrl;

  const SessionModel({
    required this.sessionId,
    required this.ownerUid,
    required this.ownerPhone,
    required this.ownerName,
    required this.ownerLat,
    required this.ownerLng,
    required this.ownerAccuracy,
    this.receiverUid,
    this.receiverName,
    this.receiverLat,
    this.receiverLng,
    this.receiverAccuracy,
    this.receiverJoined    = false,
    this.receiverJoinedAt,
    this.state             = 'active',
    this.kind,
    this.walkExpiresAt,
    this.walkConfirmedSafe = false,
    this.walkNote,
    this.walkMode,
    this.walkScheduledFor,
    this.walkGraceSeconds,
    required this.createdAt,
    required this.updatedAt,
    required this.isActive,
    required this.shareUrl,
  });

  bool get hasBothLocations =>
      receiverLat != null && receiverLng != null;

  bool get isPending => state == 'pending';
  bool get isActiveState => state == 'active';
  bool get isEnded => state == 'ended';

  /// True for Walk With Me sessions. The countdown + "Confirm safe"
  /// UI lives in the walk-active screen; a regular live session falls
  /// through to the existing live-session renderer.
  bool get isWalkSession => kind == 'walk';

  /// Returns the remaining time until the walk timer fires SOS, or
  /// zero when already expired. Negative durations are clamped to
  /// zero so the UI doesn't show "minus five minutes".
  Duration walkRemaining(DateTime now) {
    final expires = walkExpiresAt;
    if (expires == null) return Duration.zero;
    final delta = expires.difference(now);
    return delta.isNegative ? Duration.zero : delta;
  }

  /// True once the timer has reached zero and the user has not
  /// confirmed safe. Walk-active screen uses this to fire SOS.
  bool walkShouldDispatchSos(DateTime now) {
    if (!isWalkSession) return false;
    if (walkConfirmedSafe) return false;
    final expires = walkExpiresAt;
    if (expires == null) return false;
    return !now.isBefore(expires);
  }

  /// Remaining grace-window time after walkExpiresAt before SOS
  /// fires. Returns zero past the grace window OR for non-walk
  /// sessions OR for sessions with no walkExpiresAt.
  ///
  /// The Safety Timer active screen uses this to render the
  /// "Are you OK?" prompt countdown. Default grace is 30 s.
  Duration walkGraceRemaining(DateTime now) {
    if (!isWalkSession) return Duration.zero;
    final expires = walkExpiresAt;
    if (expires == null) return Duration.zero;
    final grace = Duration(seconds: walkGraceSeconds ?? 30);
    final graceEnd = expires.add(grace);
    final delta = graceEnd.difference(now);
    if (delta.isNegative) return Duration.zero;
    return delta;
  }

  /// True for the Live Timer sub-mode (countdown from now + duration).
  /// False for Scheduled Check-in, fall mode, or legacy walks.
  bool get isLiveTimerSession =>
      isWalkSession && walkMode == 'timer';

  /// True for the Scheduled Check-in sub-mode (countdown to a
  /// future wall-clock time; once reached, jumps to prompt).
  bool get isScheduledCheckInSession =>
      isWalkSession && walkMode == 'scheduled';

  factory SessionModel.fromMap(Map<String, dynamic> d, String id) {
    return SessionModel(
      sessionId:        id,
      ownerUid:         d['ownerUid']      ?? '',
      ownerPhone:       d['ownerPhone']     ?? '',
      ownerName:        d['ownerName']      ?? '',
      ownerLat:         (d['ownerLat']      ?? 0.0).toDouble(),
      ownerLng:         (d['ownerLng']      ?? 0.0).toDouble(),
      ownerAccuracy:    (d['ownerAccuracy'] ?? 0.0).toDouble(),
      receiverUid:      d['receiverUid'],
      receiverName:     d['receiverName'],
      receiverLat:      d['receiverLat']      != null
          ? (d['receiverLat']      as num).toDouble() : null,
      receiverLng:      d['receiverLng']      != null
          ? (d['receiverLng']      as num).toDouble() : null,
      receiverAccuracy: d['receiverAccuracy'] != null
          ? (d['receiverAccuracy'] as num).toDouble() : null,
      receiverJoined:   d['receiverJoined']   ?? false,
      receiverJoinedAt: (d['receiverJoinedAt'] as dynamic)?.toDate(),
      state:            d['state'] ?? 'active',
      kind:             d['kind'],
      walkExpiresAt:    (d['walkExpiresAt'] as dynamic)?.toDate(),
      walkConfirmedSafe: d['walkConfirmedSafe'] ?? false,
      walkNote:         d['walkNote'],
      // Safety Timer fields (defaults to null for legacy docs
      // written before this feature shipped). Round-trip via
      // `toDate()` on Firestore Timestamps; ints stay ints.
      walkMode:         d['walkMode'],
      walkScheduledFor: (d['walkScheduledFor'] as dynamic)?.toDate(),
      walkGraceSeconds: d['walkGraceSeconds'] is int
          ? d['walkGraceSeconds'] as int
          : (d['walkGraceSeconds'] is num
              ? (d['walkGraceSeconds'] as num).toInt()
              : null),
      createdAt:        (d['createdAt'] as dynamic)?.toDate() ?? DateTime.now(),
      updatedAt:        (d['updatedAt'] as dynamic)?.toDate() ?? DateTime.now(),
      isActive:         d['isActive'] ?? false,
      shareUrl:         d['shareUrl'] ?? '',
    );
  }

  Map<String, dynamic> toMap() => {
    'ownerUid':       ownerUid,
    'ownerPhone':     ownerPhone,
    'ownerName':      ownerName,
    'ownerLat':       ownerLat,
    'ownerLng':       ownerLng,
    'ownerAccuracy':  ownerAccuracy,
    'receiverUid':    receiverUid,
    'receiverJoined': receiverJoined,
    'state':          state,
    'kind':           kind,
    'walkExpiresAt':  walkExpiresAt,
    'walkConfirmedSafe': walkConfirmedSafe,
    'walkNote':       walkNote,
    // Safety Timer fields — only written when set so legacy
    // readers don't see null keys they don't expect.
    if (walkMode != null)         'walkMode':         walkMode,
    if (walkScheduledFor != null) 'walkScheduledFor': walkScheduledFor,
    if (walkGraceSeconds != null) 'walkGraceSeconds': walkGraceSeconds,
    'isActive':       isActive,
    'shareUrl':       shareUrl,
  };

  SessionModel copyWith({
    double?   ownerLat,      double?   ownerLng,   double?   ownerAccuracy,
    String?   receiverUid,
    String?   receiverName,
    double?   receiverLat,   double?   receiverLng, double?  receiverAccuracy,
    bool?     receiverJoined, DateTime? receiverJoinedAt,
    String?   state,
    String?   kind,
    DateTime? walkExpiresAt,
    bool?     walkConfirmedSafe,
    String?   walkNote,
    String?   walkMode,
    DateTime? walkScheduledFor,
    int?      walkGraceSeconds,
    DateTime? updatedAt,     bool?     isActive,
  }) => SessionModel(
    sessionId:        sessionId,
    ownerUid:         ownerUid,
    ownerPhone:       ownerPhone,
    ownerName:        ownerName,
    ownerLat:         ownerLat         ?? this.ownerLat,
    ownerLng:         ownerLng         ?? this.ownerLng,
    ownerAccuracy:    ownerAccuracy    ?? this.ownerAccuracy,
    receiverUid:      receiverUid      ?? this.receiverUid,
    receiverName:     receiverName     ?? this.receiverName,
    receiverLat:      receiverLat      ?? this.receiverLat,
    receiverLng:      receiverLng      ?? this.receiverLng,
    receiverAccuracy: receiverAccuracy ?? this.receiverAccuracy,
    receiverJoined:   receiverJoined   ?? this.receiverJoined,
    receiverJoinedAt: receiverJoinedAt ?? this.receiverJoinedAt,
    state:            state            ?? this.state,
    kind:             kind             ?? this.kind,
    walkExpiresAt:    walkExpiresAt    ?? this.walkExpiresAt,
    walkConfirmedSafe: walkConfirmedSafe ?? this.walkConfirmedSafe,
    walkNote:         walkNote         ?? this.walkNote,
    walkMode:         walkMode         ?? this.walkMode,
    walkScheduledFor: walkScheduledFor ?? this.walkScheduledFor,
    walkGraceSeconds: walkGraceSeconds ?? this.walkGraceSeconds,
    createdAt:        createdAt,
    updatedAt:        updatedAt        ?? this.updatedAt,
    isActive:         isActive         ?? this.isActive,
    shareUrl:         shareUrl,
  );
}

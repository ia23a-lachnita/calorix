# Tell the owner when a background estimate does not finish

## Problem

`recoverTier1Meal` alerts only after a ready result. A closed app stays silent when:

1. the server records `failed` (no food, provider error);
2. the network returns after the ten-minute send window, so the worker exits without a check;
3. the network returns after the ready push expired (`ttl` 300 s);
4. the worker hits a definite local failure (unreadable photo, account mismatch).

## Change

**Server, `functions/src/tier1-recovery.ts`.** `notifyReady` becomes `notify(token, attemptId, kind, send)` with kind
`tier1_ready` or `tier1_failed`. After `ref.update(failure)` commits, send `tier1_failed` with the same token
validation, limiter, 2 s bound, priority, ttl and redaction. The payload holds the kind and attempt ID only, never the
category. Only the transaction winner sends. Installed builds ignore unknown kinds.

**Client, `estimate_alerts.dart`.** Parse both kinds. Extract one display function used by the FCM handler and the
worker. It builds its own device object, never the UI isolate's `_alerts`. It re-reads opt-in, permission and the matching local meal. A failure requires
`alertMeal(meals, id)` to match and that meal to still hold the pending attempt (`meal.attempt?.id == id`), so a handled or edited meal never alerts. Both kinds use the existing notification ID,
channel, private visibility and `onlyAlertOnce`, so a push and a worker alert for one attempt collapse into one.
Failure text: "Estimate not finished" / "Open Ravlo to try again or enter the meal yourself."

**Client, `estimate_recovery.dart`.** `backgroundEstimate` gains an optional
`Future<void> Function(String id, {required bool failed})? alert`.

- `resolveEstimate(statusOnly: true)`: when the server has no record, or a first-anonymous attempt was never bound, throw
  `EstimateWaiting` inside the send window (as now) and `AnalysisFailure(EstimateFailure.timeout)` once
  `!attempt.canSend(now())`. A tapped alert then clears the pending state and shows a real failure. This is an existing
  bug: today the tap says "Your request is saved" and leaves the meal pending for 24 hours.
- `backgroundEstimate` returns true silently for a missing meal, or an attempt that is 24 hours old or starts in the future.
- Inside the send window: photo path and file guards, requests and return values unchanged. A caught `AnalysisFailure`
  also calls `alert(failed: true)`. A ready result does not call it; the server push covers that.
- Outside the window and under 24 hours: skip the photo guards and run one status-only check. It must never upload or
  sign in. Ready calls `onReady` and `alert(failed: false)`. `AnalysisFailure` calls `alert(failed: true)`.
  `EstimateWaiting` (still processing) and `_Changed` stay silent. Any other error returns false. WorkManager's
  exponential backoff retries it and the 24-hour check ends it.
- `alert` errors are swallowed and never change the return value. The worker still never writes meals.json.

**`main.dart`.** Pass the display function as `alert`.

## Unchanged

Consent text and window, one inference per attempt, Firestore schema and rules, 24-hour retention, opt-in default off.

## Tests first

Emulator: failed attempt alerts once after commit, holds no category or token in storage, delivery errors do not fail
the response, duplicate submits alert once. Dart: the four cases above, transport error past the window retries,
no upload or sign-in past the window, edited and deleted meals stay silent, a tapped alert
for a never-sent photo clears the pending state, both kinds parse, unknown kinds ignored.

## Ship

Verify, deploy `recoverTier1Meal` only, signed APK from CI, Samsung check with a no-food photo and an expired offline send.

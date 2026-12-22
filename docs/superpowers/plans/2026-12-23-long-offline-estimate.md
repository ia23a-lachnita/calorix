# Photo sent while offline for longer than 30 seconds

## Seen on the Samsung (build `e053986`, Battery Saver and VPN on)

Send at 00:02:48 with Wi-Fi off, then Home. Wi-Fi returned at 00:13:25. No photo was sent and no alert had arrived by 00:18:45.
The queued expedited job started at once because the VPN keeps the "connected" constraint satisfied. It polled for 30 s, failed,
and WorkManager retried it as an ordinary job. Battery Saver blocks the network of ordinary background jobs
(`blocked=BATTERY_SAVER`, `CONNECTIVITY` unsatisfied), so the retry waits until Ravlo is opened. Reopening it gave the right
message and only two status checks. Earlier checks reconnected within 30 s and missed this.

## Change

1. **Keep trying inside the send window.** When a queued offline job ends without an answer and the saved meal can still be sent
   (re-read it: consent, revision, `canSend`), register a new expedited job for the same attempt as the last step, then finish
   the current one with `true`. An expedited retry is not blocked by Battery Saver.
   - Round 0 stays as it is (up to 30 s of polling). Rounds 1 to 10 poll for up to 60 s.
   - A failed round of any kind lasts at least 60 s before the next is registered, also when a transport is visible, so a
     captive portal or DNS failure cannot spin and use up the expedited quota.
   - Unique work name `<task>-<id>-<round>`: `keep` on a running name is ignored and `replace` would cancel the running job.
     Input carries `round`. Tag every round `<task>-<id>`.
   - If registering fails, return `false` as today. The status check before every upload stays.
2. **Tell the owner even if no job may run.** When an offline send is queued, schedule a local notification for
   `attempt.started` + 10 min 30 s with the existing "Estimate not finished" text, channel, private visibility and payload.
   Use `zonedSchedule`, `inexactAllowWhileIdle` and `TZDateTime.from(..., tz.UTC)`: no exact-alarm permission, no network, no
   timezone database. Only when alerts are switched on and allowed. A failure to schedule never affects sending.
   The reminder has its **own notification ID**, derived from the attempt ID, so clearing it never removes a ready alert.
3. **No stale reminder.** Clear it, pending or already shown, by attempt ID:
   - when the background job settles (`backgroundEstimate` returned `true`, which includes "server is processing");
   - in the message handler for a `tier1_ready` or `tier1_failed` message, before showing the alert;
   - when the foreground saves, fails or discards the result, and when it gets "processing" for a submitted photo;
   - when the meal is deleted, or edited so that the attempt no longer applies;
   - switching alerts off clears all pending ones as well as shown ones.
4. Manifest: add only `ScheduledNotificationReceiver` (not exported). No boot receiver: after a restart the meal still settles
   when Ravlo opens.

Out of scope: iOS, online sends, server changes, longer send window.

## Checks

Unit tests for each rule above, first failing. On the Samsung with Battery Saver and VPN on: (a) offline 2 minutes, app closed:
one photo is sent after reconnect and "Estimate ready" arrives; no reminder follows. (b) offline 12 minutes: "Estimate not
finished" arrives while still offline, and no photo is sent later. Battery Saver may delay an inexact alarm by up to about 15 min.

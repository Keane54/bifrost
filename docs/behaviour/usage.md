# Usage: behaviour

Claude plans limit how much you can use them over two rolling windows, one of five hours and one
of seven days. Bifrost shows how much of each window you've used in the Usage HUD, and the usage
notification warns you when a window gets close to its limit. This page covers the rules behind
both, which live in `BifrostSessions/Model/Usage/`, along with the services in
`BifrostSessions/Services/Usage/`: the poller that fetches the account values, and the monitor and
store behind the usage notification. It also covers the time texts that the panels and
notifications share. `docs/ports/usage/DELIBERATE-DIFFERENCES.md` lists where they deliberately
differ from the Electron app.

## Time texts

Every time Bifrost shows in a panel or a notification follows one style: a 24-hour clock, no
commas, and English day and month names, whatever language and region your Mac uses. Only the
time zone changes a text, and each one uses the Mac's zone. The texts are in `TimeText`.

| Text | Looks like | Where it's used |
| --- | --- | --- |
| `clock` | `09:07` | Part of `clockOrDay` and `when` |
| `dayClock` | `Thu 14:03` | Part of `clockOrDay` |
| `clockOrDay` | `14:05` on the same day, else `Fri 13:00` | The Usage HUD and the usage notification |
| `clockMs` | `09:07:03.045` | The Event log |
| `when` | `09:07` on the same day, else `Wed 4 Nov 14:03` | Show Info and the update rows of Settings |
| `duration` | `less than 1 min`, `59 min`, `1 h 02 min`, `1 d 1 h` | Reset times and session lengths |
| `age` | `59 s`, `1 min`, `1 h`, `1 d` | The Overview's Activity column and the source at the top of the Usage HUD |

- "The same day" means the same date as now in the time zone, so 23:30 UTC on 4 November already
  counts as 5 November in Tokyo.
- A duration counts whole minutes. Anything under a minute, including a negative length, is
  "less than 1 min". Under an hour it's the minutes, under a day it's the hours and two-digit
  minutes, and from a day on it's the days and hours.
- `clockMs` shows the exact millisecond, and a time before 1970 counts back from the second
  before it, so one millisecond before 1970 shows `23:59:59.999`.
- The day and month names come from macOS's British English (en_GB) data, so September shows as
  `Sep`.
- An age is in whole units, and a time after now shows `0 s`. The Overview also asks for the time
  until the age text next changes (at most an hour) so it can update the cell just then.

## Where the usage values come from

Bifrost has two sources for usage values. The account values come from the usage endpoint of your
Anthropic account, which Bifrost polls when account usage is on in Settings. The session values
come from the usage lines that Claude Code sessions send through Live details, and the newest of
those lines becomes the session snapshot. `UsageSource.pick` chooses between them, and the Usage
HUD and the usage notification both use it, so they can't disagree.

- The account values win while they're 15 minutes old or less, even when they lack a window that
  the session values have, and also when their time is after now.
- Older account values fall back to the session values. With neither, there's no source.
- A limit is high from 90 percent, judged on the rounded percent. The HUD then draws its bar in
  red, and Bifrost shows the usage notification. Above 70 percent, up to 89, the limit is raised,
  and the HUD draws its bar in amber. The usage notification doesn't change with the raised level.
- The account values also say whether extra usage (spending beyond the plan) is on, and how much
  of it you've spent ("Extra usage" below). Both are unknown until an answer from the account
  gives them.

## The account values

With account usage on in Settings, Bifrost asks your Anthropic account for its usage directly,
so the numbers are there even before any session has sent a usage line. `AccountPoller` runs the
polls, `AccessToken` reads your login and `AccountAnswer` reads what the endpoint sends back.

### When it polls

The poller polls as soon as it starts and then every five minutes. Opening the Usage HUD polls as
well, so the HUD shows fresh values, but never while a poll is running, never within a minute of
the last poll and never during the wait after a rate limit. A poll from the HUD restarts the
five-minute timer.

One more poll comes early. When a session reports a limit at 100% and extra usage was on in the last
good answer, the next poll comes a minute later instead of up to five, once for each period of that
limit. That's when the account may start to spend credits, and a minute gives the first of it time
to show. It needs Live details, as that's how a session reports its limits. When both limits are
full, the one that resets last counts, so while the week is full a 5-hour limit brings no poll of
its own.

Bifrost doesn't go on polling every minute after that. The endpoint has no documentation, but people
have reported 429 answers for polls every 30 seconds to 30 minutes, sometimes for hours, and Claude
Code's own page says that its `/usage` often fails because the endpoint is rate limited. After a 429
Bifrost waits 15 minutes, so polling faster could easily mean noticing later.

Each poll reads the token again, then sends one request:

- The token is the access token of your Claude Code login, which Bifrost reads from the macOS
  Keychain with `/usr/bin/security find-generic-password -s "Claude Code-credentials" -w`. macOS
  may ask you to allow that, so the read has a 2-minute limit, which leaves you time to answer. The
  login must have a `claudeAiOauth` object with a non-empty `accessToken` and
  a numeric `expiresAt`. A token that expires within the next minute counts as no token, because
  it could expire during the request. That minute counts from the end of the read, as the question
  can wait longer than that for its answer.
- Bifrost uses only the access token: it never keeps the refresh token, and it never refreshes
  the login. Claude Code does that itself, and the next poll picks up the new token.
- The request is a GET to `https://api.anthropic.com/api/oauth/usage` with the token as a bearer
  token, the header `anthropic-beta: oauth-2025-04-20` and `User-Agent: Bifrost`, and it has a
  10-second limit. The whole poll ends after 145 seconds, even when the request hangs.

### What each answer does

Every poll ends with one of three results, ok, no data or failed, which the poller keeps for health
reporting. Most problems keep the last good values on screen, because they say nothing about your
usage. A no to the Keychain question, an expired login or an unusable answer clears them, and what
your sessions report shows straight away.

| What happens | The values | Result |
| --- | --- | --- |
| A good answer | Replaced | ok |
| No Claude Code login in the Keychain | Kept | no data |
| A login with no usable token, such as an expired one | Kept | no data |
| You refuse the Keychain read | Cleared, and the polling stops | no data |
| Nobody answers the Keychain question within 2 minutes | Kept, and the polling stops | no data |
| 401 or 403: the login has expired | Cleared | no data |
| 429: rate limited | Kept, and the next poll waits 15 minutes | no data |
| Another status that isn't 2xx, including a redirect | Kept | failed |
| No answer at all, or the body can't be read | Kept | failed |
| A body over 1,000,000 bytes, not JSON, or with no usable window | Cleared | failed |
| No end within 145 seconds | Kept | failed |

When you say no to the Keychain question or leave it unanswered, Bifrost doesn't ask again every
five minutes. It reads nothing more until you turn Account usage off and on again or restart
Bifrost, and opening the Usage HUD doesn't read either. After a no, the session values take over at
once, even when the last account values are only minutes old (user decision, 2026-12-22). No answer
isn't a no, as you may just be away, so then the account values stay until they're 15 minutes old.
`security` ends with 51 or 128 after a refusal (the low byte of `errSecAuthFailed` and of
`errSecUserCanceled`), and with 44 when there's no Claude Code login.

Two of these need something from you, so a line under Account usage says so, in Settings > General
and in the Setup dialog (`AccountPoller.problem`):

| Problem | Text | How it ends |
| --- | --- | --- |
| The read wasn't allowed: a Deny, or no answer, at the first question or at a later one, such as after you took the access away in Keychain Access | Bifrost didn't get permission to read your Claude Code login, so updates have stopped until you turn this off and on again. | Turning the setting off clears it, and turning it on reads again |
| There's no login, such as after you sign out of Claude Code, or when you use it with an API key | Bifrost can't find a Claude Code login, so there are no updates until you sign in to Claude Code with your Claude plan. | The polls carry on, so the next one after you sign in clears it. Turning the setting off and on, or opening the Usage HUD, gets there sooner |

An expired login needs nothing from you, as Claude Code renews it, so it shows no line and the next
poll tries again.

### Allow and Always Allow

macOS keeps a list of programs that may read each Keychain item. When it asks, it names `security`
and not Bifrost, because that's the program that does the reading.

- **Allow** covers one read. Bifrost starts `security` afresh for every poll, so macOS can ask again
  at the next one, five minutes later or when you open the Usage HUD.
- **Always Allow** puts `security` on the item's list, so the question stops. That access is the
  tool's and isn't limited to Bifrost, as the list names programs and not who started them.

"How this works" in the Setup dialog says the same in short, and recommends neither.

### Reading the answer

The endpoint isn't documented, so the parse is careful and ignores every key it doesn't know.

- The five-hour window comes from `five_hour` and the seven-day window from `seven_day`, each with
  a `utilization` percent and a `resets_at` time. When `seven_day` is missing or unusable, the
  first usable `weekly_all` entry of the `limits` list stands in, with its `percent`.
- A percent must be a number of 0 or more, and anything above 100 counts as 100. A reset time must
  be ISO 8601 with seconds and a zone, which is the form the Live usage lines use as well.
- An answer needs at least one usable window. Without one, it's an unusable answer.
- The extra usage flag comes from `extra_usage.is_enabled`, and only when that's a true or false
  value. The spend, the spending limit and the currency come from `used_credits`, `monthly_limit`
  and `currency` next to it. An amount must be a number of 0 or more, and one that's missing just
  stays unknown.
- `AccountPoller.extraUsage` keeps the flag of the last good answer with its time, also when an
  expired login or an unusable answer clears the values. A good answer without a flag, a no to the
  Keychain question and turning the setting off forget it.

### Stopping, and keeping the token safe

Turning account usage off stops the polling and clears the values, and a poll that's still running
changes nothing once it ends. A rate-limit wait outlasts the stop, so turning the setting off and
on again can't hammer the endpoint.

The token only lives in memory for the length of one request, and it goes to the fixed URL above
and nowhere else. Each request has its own ephemeral session with no cookies, no cache and no
saved credentials, and that session refuses every redirect. Bifrost never logs the token, writes
it to a file or shows it: a log line names a fixed reason and at most an HTTP status.

## Extra usage

Extra usage credits pay for what your account uses beyond its plan. Bifrost only looks on: it never
buys credits, turns extra usage on or changes a limit, and it doesn't stop a session from using
them. The rules are in `ExtraUsage.swift`.

**What Bifrost can't know.** Nothing it receives says that credits are being used right now. Claude
Code has a flag for that in the event stream of its SDK, but background sessions give Bifrost no
stream, and the other runs only print their final result. What Bifrost does get is the spend that
the account reports at each poll. When that goes up from one poll to the next, credits were used in
between, somewhere on your account, and that's all Bifrost says. It could've been another device,
or a session outside Bifrost.

These are separate facts, and only the last one ever counts as use:

| What Bifrost sees | What it means |
| --- | --- |
| Extra usage is on | Your account may use credits. Nothing's been spent because of that |
| A limit at 100% | The plan's allowance in that window is used up. Fast mode and some models use credits well before it, and with extra usage off nothing's spent after it |
| A spend above nothing | Credits were used at some time in this billing period |
| No fresh account values, or no extra usage in them | Bifrost doesn't know about the spend, and shows nothing about it |
| The spend went up between two polls | Credits were used recently |

**When the spend counts as gone up.** `AccountPoller` compares each good answer with the one before,
and keeps the times of the two in the account values. They have to be in the same currency, and each
window that both answers have must reset within 15 minutes of where it did before. The time between
them doesn't matter: after hours of failed polls or a night's sleep, the next answer still shows
what was spent in the meantime, and the text says since when. Only a 5-hour window that was over by
the second answer can be followed by another one, or the first use of a new day wouldn't count. A
7-day window in only one of them doesn't match, and neither does a pair with no window in common.
Any other answer is only a new starting point:

- In a new billing period the spend starts again, so it goes down.
- The first poll after the 7-day window resets can't show a rise, so the notice goes until the next
  rise and then starts from a new time. On a plan with only a 5-hour window, that one does the same.
- Another account nearly always resets at other times, so its spend isn't compared with the last
  account's. That needs no look at who's signed in, though two accounts could reset together by
  chance. An expired login clears the values too.
- After a restart the first answer has nothing before it. Whatever was used in the meantime is in
  the spend, but doesn't count as recent.

A rise counts as recent for 15 minutes after the poll that showed it. Failed polls don't change
that, and once it's older the next poll takes it away. While the spend keeps going up, "since" stays
at the poll before the first rise, and the amount of the rise is what was spent since then.

The time can be wrong when the provider corrects an amount or reports it late. An amount that's
corrected upwards counts as a rise, and credits that show up late were used before the time in the
text. Bifrost can't tell either from new use.

With Account usage off there are no polls, so Bifrost knows nothing about the spend. The same goes
for an answer without an amount, which may be what you get with no spending limit set. Bifrost also
can't say which sessions run on an API key or a cloud provider, as nothing it receives tells it so.

### What you see

- **The notice** sits above the bars in the Usage HUD while a rise is recent, with an amber sign
  beside it: "Extra credits used since 14:05", and under it "On your account, from any device.".
- **"Extra usage"** has the bottom of the HUD to itself and is always there, with a value on its
  right and a detail under it. It has the plain look, as what was spent may be from weeks ago.
- **"Manage usage"** is beside the detail once Bifrost knows something about extra usage, and opens
  the provider's usage page in your browser. With Keyboard navigation on in macOS, Tab reaches it
  and Space opens the page.
- **The Usage HUD button** in the side bar has an amber dot while a rise is recent, and its tooltip
  says "Usage HUD - extra credits used recently". The dot goes at the end of a poll, so after a rate
  limit it can stay a few minutes longer than the notice. The Fixed layout has no side bar, but its
  right column shows the Usage HUD, and while that column is hidden the button that shows it has the
  same dot and tooltip.

The value and the detail depend on what the account said:

| What Bifrost knows | Value | Detail |
| --- | --- | --- |
| Something was spent, and there's a limit | $12.34 of $50.00 | $37.66 left this billing period |
| Something was spent, and the answer gives no limit | $12.34 | Spent this billing period |
| Something was spent, and extra usage is off | The same amount | Disabled or used up |
| It's on, and the account says nothing was spent | On | Nothing spent this billing period |
| It's on, and there's no spend that Bifrost can show | On | Spend unknown |
| It's off | Off | Disabled or used up |
| It was on in an old answer | On | As of 14:05, newer spend unknown |
| It was off in an old answer | Off | Disabled or used up, as of 14:05 |
| Nothing, such as with Account usage off | - | Unavailable |

- The account says off both when extra usage is turned off and when the credits can't pay for more,
  so "Disabled or used up" covers both.
- A missing limit doesn't mean there isn't one, so the HUD never says "unlimited".
- "Nothing spent" needs an answer that gives a spend of zero. When the answer has no spend, or one
  that Bifrost can't write as money ("The amounts" below), it says "Spend unknown", because a
  missing notice would otherwise read as if nothing was spent.
- An answer counts as old after 15 minutes, and at once after an expired login, as the next one can
  be another account's. The time in the text is when the answer came. Bifrost asks for nothing extra
  to get it.
- Should an answer give a spend but not say whether extra usage is on, the amount shows with "Spent
  this billing period", as nothing says that what's left can be used.

### The amounts

The unit isn't certain: Claude Code documents minor units, such as cents, for the same fields in its
own usage report, and Bifrost reads them that way, but the endpoint has no documentation. If the
amounts are ever out by a hundred beside the provider's usage page (`docs/hands-on-tests.md`),
that's why. `ExtraUsageRules.showsAmounts` takes them out of the Usage HUD and the notification, and
nothing else depends on it. `ExtraUsageRules.money` is the only place that knows the unit.

An amount shows in the currency that the answer gives with it. `MoneyText` writes it the way your
region does, except that US dollars always have a plain "$", and Bifrost never converts it. The
currency can be missing from the answer and no default is documented, so an amount without one
doesn't show. An amount also stays out when its currency doesn't have two decimals, apart from
Japanese yen: macOS and the ISO standard disagree about some of them, such as Hungarian forint, and
the amount would be out by a hundred. These three can each have their own currency:

| Money | Its currency |
| --- | --- |
| Your subscription | Bifrost never sees it |
| Extra credits | The `currency` of the answer, which covers the spend and the limit. Whether your bill is in it too isn't documented |
| The cost of a session | Always US dollars. Claude Code works it out from token counts and list prices, so it's an estimate and not a bill |

### The notification

The first rise of a stretch of use gives one notification, "Extra credits used", with "$0.42 since
14:05." under it. The amount is the rise since that time and never the total of the billing period.
Without an amount it says "Since 14:05.". A click opens the Usage HUD. It follows the Notifications
setting, and it's separate from the warnings for a limit that gets close (below).

One stretch gives one notification, however many sessions there are and however long it lasts. A
stretch is over once the spend hasn't gone up for an hour, and the next rise then notifies again,
whatever the limits say:

- An hour is longer than the gaps in steady use. Two rate limits in a row can put 40 minutes between
  two rises, and an agent can wait a while for a build. The rest is room for spend that the provider
  reports late, as nothing says how late that can be. More than an hour late counts as new use.
- Every rise moves the end of the quiet time to an hour after it, also with Notifications off, so
  turning the setting on in the middle of a stretch doesn't notify late.
- The quiet time is `extraUsageQuietUntil` in `usage-alerts.json`, so a restart doesn't repeat the
  notification, and failed polls don't touch it. A time that's further ahead than a rise can set
  means that the clock went back, so it doesn't count. If that happens during steady use, there can
  be a second notification for the same stretch.
- The quiet time belongs to this Mac and not to an account. After a change of account within the
  hour, the first use on the new one shows the notice and the dot but gives no notification.

## The Usage HUD

The HUD opens with a thin strip that says where the values came from and how old they are. Under it
is a bar for each window, and extra usage has the bottom to itself. `UsageView.of` works out the
strip and the bars, and "Extra usage" above has the rest.

- There are normally two bars, "5-hour limit" then "7-day limit". Some plans have no 5-hour
  window, so a source with a 7-day window and no 5-hour window shows only the 7-day bar, and the
  5-hour bar comes back as soon as its window does. A source with neither window keeps both bars.
- A bar with no window says "No data for this limit yet.", except for a missing 5-hour window in
  the account values, which says "No 5-hour limit right now.".
- With no source at all, both bars say "No data" and the strip says only "No usage data yet.", or
  "No usage data since 14:05." when the account values have only become too old.
- A bar's percent is the used percent rounded to a whole number and kept between 0 and 100, and
  the bar is raised from 71 and high from 90 (`UsageLevel`). Both bars follow the same levels. A
  value that isn't a finite number shows "-" rather than 0%.
- Under each bar is the time until the reset and the reset time, such as
  "Resets in 2 h 05 min (14:05)" or "Resets in less than 1 min (12:00)".
- Once the reset time has passed, including the exact moment of the reset, the old percent is
  wrong and the new one isn't known until the next message. The bar then shows "-" and how long
  ago the reset was, such as "Reset 3 min ago", as Show Info does.
- The strip has the source on the left and the age of its values on the right: "Anthropic account"
  and "3 min ago", or the session and the age of its usage line, as in "From storefront" and
  "2 min ago". A session name that's too long for the strip is cut with "…", so the age always
  shows.

### The panel

You open the HUD from its button in the side bar, with its key (Cmd+U by default), or by clicking a
usage notification, which brings the window forward first. It's an ordinary panel, 360 by 286 units
when it first opens, which is high enough for the notice too. "Manage usage" is its only control and
can take the keyboard focus, but the panel itself never does. When the frame is too low for
everything, the strip and the limits stay on top and the rest scrolls under them, starting with the
notice. In a frame so low that the limits would leave no room for the notice, such as the smallest
one of 200 by 120, everything under the strip scrolls together and the notice comes first. In the
Fixed layout the box is high enough for all of it without a notice, and with one the notice shows
and extra usage needs a scroll. Bifrost's lowest windows leave that box less room, so extra usage
scrolls there too. In a narrow frame the detail wraps and the amount goes under "Extra usage", so
the amount and the link always stay whole. The panel lives in `BifrostSessions/UI/Usage/`:
`UsageHUDPanels` makes its body and keeps its values, and `UsageHUDPanel` lays them out.

- Each bar has its label and percent on one line, the bar itself under them, and the reset text
  under that. The bar is teal (`#5fb3c9`) up to 70 percent, amber (`#d4730a`) above 70 and red
  (`#dc2626`) from 90, on a track in the hairline colour. Those three only say how full a limit is.
  Everything else has the colours and the type of the rebuilt panels (`look.md`), so the sign of the
  notice and the dot are in `needsYou`.
- The strip is in `second` on a slightly darker ground, with a hairline under it. Another hairline
  runs over the full width above extra usage, whose value is in `strong` and whose detail is in
  `second`.
- A limit always keeps its distance from what scrolls under it.
- New values show as soon as they arrive, whether that's a usage line from a session or an answer
  from the account. The clock the texts are worked out from moves on every 30 seconds while the
  panel is open, so an age like "3 min ago" keeps up without a new value.
- Each time the HUD shows, it asks the poller for fresh account values: when it opens, when its
  minimised frame comes back from the side bar, when its tab becomes the active tab again, and
  when you reopen the window while the HUD is showing in a frame. The poller still polls at most
  once a minute, so flicking between tabs doesn't hammer the endpoint, and with account usage off
  there's no poll at all.
- VoiceOver reads each bar as one element, with its label, percent and reset text together. The
  strip is one element too, read as a sentence such as "From your Anthropic account, updated 3 min
  ago.", and so is extra usage, with "Manage usage" as a link of its own.

## The usage notification

When either window reaches 90 percent, Bifrost shows a notification, so you can ease off before
Claude Code stops, or before extra usage starts costing real money. Each window gets one
notification per reset period, so a busy afternoon doesn't fill Notification Centre.
`UsageAlertRules` holds the rules, `UsageAlertMonitor` checks them whenever new values come in,
and `UsageAlertStore` remembers which periods have already had their notification.

### When it shows

The monitor has no timer of its own. It checks the rules each time the account values or the
session snapshot change, and it picks between them with `UsageSource.pick`, so it always looks at
the same values as the Usage HUD.

- A window notifies when its rounded percent is 90 or more and its reset time is still ahead. The
  rounding matches the red of the HUD, so 89.5 percent notifies and 89.4 doesn't. When
  both windows qualify at once you get two notifications, the 5-hour one first.
- A period is known by its reset time, and each window notifies once per period. The account
  values and the session values can disagree slightly about that time, so a reset time up to 15
  minutes after the one Bifrost remembers still counts as the same period. Bifrost also moves the
  remembered time forward whenever a later reset time in the same period comes in, so small steps
  can't add up to a new period. A reset time more than 15 minutes later is a new period, and it
  notifies again. So does one more than 15 minutes earlier, as that's another account or plan.
- When macOS refuses the notification, nobody saw it, so its period stays open. Bifrost leaves the
  limits alone for 5 minutes, and the next value after that tries again. If you allow notifications
  in the meantime, you still get the warning.
- The Notifications setting turns the notification off. While it's off, Bifrost still follows the
  reset time of a period it has already notified, but it doesn't mark new periods as notified, so
  after you turn the setting back on the next value in that period can notify.
- The notification shows even while the Bifrost window has the focus, unlike the notification for
  a red box.

### What it says

| Extra usage | Title | Body |
| --- | --- | --- |
| Off | `5-hour limit at 92%` | `Claude Code stops at 100% until the limit resets at 14:05.` |
| On | `Extra usage is on` | `5-hour limit at 92%. After 100%, extra usage costs real money. Resets at 14:05.` |
| Not known | `5-hour limit at 92%` | `After 100%, sessions stop, or cost real money if extra usage is on. Resets at 14:05.` |

The window is either the "5-hour limit" or the "7-day limit", and the percent is rounded and never
goes above 100. The reset time is a `clockOrDay` text, so a reset on another day reads like
`Fri 13:00`.

### Whether extra usage is on

The warning only makes sense when extra usage really is on, so Bifrost works out the flag in this
order:

1. Fresh account values (15 minutes old or less) that carry the flag decide it, whether it's on or
   off.
2. Otherwise, if the last account values that carried the flag said it's on, it stays on.
   Account values that have gone stale after a rate limit or a network error therefore keep the
   warning.
3. Otherwise Bifrost reads `~/.claude.json` in the resolved home, so a test home uses its own
   file. Only `true` at `oauthAccount.hasExtraUsageEnabled` counts. A `false` there can be old, so
   with that or anything else Bifrost doesn't know.

`ClaudeJSON` does that last read, and only just before a notification shows. The file holds account
data, so Bifrost never writes it or logs any part of it, and every problem counts as not known,
never as off: a missing file, something that isn't a regular file (such as a folder or a FIFO), a
file over 20 MB or a file that isn't JSON. The read decodes only the one key it needs, so an odd
value elsewhere in the file can't get in the way. The period is marked as notified before the read
starts, which means a value that arrives during the read can't notify a second time.

### Remembering the periods

`usage-alerts.json` in the support folder keeps the reset time of the last notified period for
each window, or `null`, so a restart (after an update, say) doesn't repeat a notification. The
quiet time of the extra usage notification is in there too, once there's been one. The file is
saved the way every store is. Writes go one at a time and the newest value wins, unknown
top-level fields survive a save, and a file that doesn't parse is copied aside before Bifrost
writes over it. A kept time has to be a whole number of milliseconds and no more than eight days
ahead. A 7-day window always resets within seven days, and a time far in the future would block
that window's notifications until then, so anything else counts as no notified period. If the
file can't be read at all, Bifrost starts with no notified periods and doesn't save, so it never
writes over a file it couldn't read.

### Not ported

The Electron app held a click on a usage notification until its next page load, and it exposed
`usage.onOpen` through its preload bridge. A native window has no page to reload and no bridge, so
neither piece has a counterpart.

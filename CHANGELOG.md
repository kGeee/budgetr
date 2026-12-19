# Changelog

All notable changes to budgetr are recorded here. Versions map to the `v*` git
tags that publish the macOS desktop app via the Release workflow.

The format is loosely based on [Keep a Changelog](https://keepachangelog.com/).

## [Unreleased]

## [0.18.1] — 2026-12-18

The first published build of 0.18. v0.18.0 was tagged, but its desktop build
failed while signing, so it was never available to download. The app is the
same; everything new is listed under 0.18.0 below.

### Fixed

- **The release build no longer runs out of open files while signing**, and it
  retries when Google Fonts returns something the build can't read.

## [0.18.0] — 2026-12-18

More ways to get your money in, a way to ask about it, and dealer gamma for
the Options desk.

**Upgrade note:** SimpleFIN is now the first choice in onboarding; Plaid works
exactly as before. The AI assistant is off until you turn it on and add your
own Anthropic API key. Gamma lives in the Options desk, which needs
Settings → Trading desk switched on, and the phone shows it only with an iOS
build that includes this release. **The Options desk now needs a free Alpaca
key**, added in Settings → Connections & API keys: Cboe's public feed, which it
used before, stopped accepting budgetr's requests.

### Added

- **SimpleFIN bank sync.** Connect your banks at SimpleFIN Bridge, paste one
  setup token in onboarding or Settings → Connections, and budgetr pulls the
  last 90 days and keeps syncing. SimpleFIN is a paid service you subscribe to
  directly; budgetr doesn't resell it. Connections sit beside Plaid links with
  the same health chips, auto-sync and Disconnect, and your edits (category,
  notes, reviewed, hidden accounts) survive each sync. Brokerage accounts sync
  balances and transactions only; SimpleFIN doesn't carry holdings.
- **Import from a bank file, YNAB or Actual Budget.** Transactions → Import
  takes a bank's CSV, OFX or QFX download, a YNAB export or personal access
  token, or an Actual Budget export. One review screen shows the accounts it
  will create or add to, how categories map and which rows budgetr already
  has, before anything is saved. A bank CSV gets a column-matching screen that
  is remembered for the next download from the same bank. Splits and transfers
  come across as splits and matched transfers, importing the same file twice
  adds nothing, and every import can be undone from the history on that page.
- **Guided Plaid setup (desktop app).** "Start guided setup" opens Plaid's
  dashboard in a pane inside budgetr beside a five-step checklist that ticks
  itself off as you go, ending with the usual key check. Only Plaid's pages
  load in the pane; anything else opens in your own browser. budgetr never
  reads the page: you copy and paste the keys yourself. The manual steps are
  still there under "Or do it yourself".
- **AI assistant (optional).** Turn it on in Settings → AI assistant, add your
  own Anthropic API key, and a chat bubble appears on every page. Ask "how did
  dining change this year?" and the answer streams in, with a chart or table
  drawn inline when one helps. Nothing is sent until the assistant is on, a
  key is saved and the one-time notice is accepted; after that, your question
  and only the figures needed to answer it go to Anthropic under your key.
  Chat history lasts until the page reloads.
- **Gamma desk.** Options → Gamma shows dealer gamma exposure for one symbol:
  the call wall, put wall and flip level over the session's candles, net
  gamma through the day, and a per-strike ladder with its 15-minute and
  one-hour change, for the nearest expiry, this week or all expiries. It reads
  the chain from Alpaca, records a snapshot every five minutes while the
  session is open, and falls back to the last one when the feed doesn't
  answer. Snapshots are kept for ten sessions.
- **0DTE gamma on the phone.** The Mac sends the nearest-expiry gamma for the
  two symbols you last opened on the Gamma desk, and Holdings on the companion
  gets a Dealer gamma row. It opens a ladder with calls to the left of the
  strike and puts to the right, each bar with its figure, the walls outlined
  and spot drawn through it, above the net line for the session. Figures are
  computed on the Mac from market-wide data; the legs you hold are not sent.
- **Home Screen and Lock Screen widgets in the native iPhone app.** The seven
  widgets from the archived Expo companion (net worth, budget pace, top
  categories, category mix, this week, the month at a glance, budget left) now
  ship as a widget extension of the native app, fed from the same summary the
  screens draw. The pace widget plots the whole month against the whole budget,
  like the Budgets tab, and shows days left. A device or TestFlight build needs
  the App Group registered first: see `docs/ios-widgets-signing-guide.html`.
- **Light mode in the native iPhone app and its widgets.** It follows the
  system appearance, with an override in the app's settings.
- **Privacy and support pages** on budgetr.dev.

### Changed

- **Option chains come from Alpaca, on your own free key.** It replaces Cboe's
  public feed for every Options page. The key is checked before it is saved,
  its secret is encrypted on your device, and a paper-account key is enough.
  When a chain can't be loaded, the page now says why. Alpaca's free quotes are
  indicative, so they can differ slightly from the market.
- **Bills like rent no longer distort the spending pace.** A budget whose spend
  keeps landing in one charge is now treated as a fixed cost automatically: it
  is read as paid or not, and left out of the even-pace line on Budgets, Home
  and the phone. Before, this needed a switch in the budget editor, so the
  month looked under pace until rent went out and over it afterwards. The
  switch is still there and now reads "on · detected"; turning it off sticks.
- The Expo companion app moved to `archive/expo-companion/`. The native app in
  `apple/` is the only phone app from here on.
- **Onboarding asks how to reach your banks.** After Welcome, a Choose step
  offers SimpleFIN or Plaid, and the welcome step links to Import for anyone
  who would rather start from a file.

### Known limits

- **Not yet run against the live services.** SimpleFIN, the YNAB token import,
  the AI assistant and the Alpaca option chains were each tested against
  recorded or synthetic data, not a real account, key or chain.
- **Index options may be missing.** Whether Alpaca's free plan lists index
  options such as SPX is unconfirmed. The Gamma desk says so when a symbol has
  no chain; SPY is the closest substitute.
- **AI assistant and privacy mode.** Privacy mode masks figures in the
  assistant's charts but not numbers written in its replies.
- **The demo banner's setup dialog is still Plaid-only.** SimpleFIN is
  reachable from Settings there.

## [0.17.0] — 2026-12-07

The recap: your year and each quarter in review, built from the real ledger.

**Upgrade note:** the phone shows a recap only once this desktop version is
running and has synced. The recap on the phone needs the native iOS build
1.0.0 (261208) or later; older companions ignore it and keep working.

### Added

- **Recap.** A new page under Ledger tells the story of a year or a quarter:
  what you spent and earned, the months side by side, your biggest day, top
  categories and merchants, what moved against the period before, how the
  portfolio did (against the S&P 500, with best and worst positions, dividends
  and closed options), where net worth started and ended, and how many months
  stayed under budget. On a wide screen it is a full page; on a narrow one it
  plays as a story. A period still in progress says so.
- **The recap on the phone.** The Mac sends up to six recaps (the year and
  recent quarters) with each sync, and the companion plays them as a
  full-screen story from a card on Today, with a receipt you can share.
  Figures are computed on the Mac; the phone only draws them.

### Fixed

- **The iOS app can be signed for TestFlight.** The project named a team ID
  that was not a team and a bundle ID that belongs to another developer. It
  now signs as `dev.budgetr.ios`.

## [0.16.3] — 2026-11-24

### Fixed

- **Net worth counts everything you own.** It used to be linked account
  balances plus — on the dashboard only — fixed-value manual assets. Manual
  holdings with a ticker (BTC-USD, a wallet's SOL-USD) and positions rebuilt
  from imported trades were left out because valuing them needs a price, so the
  Investments page could show more than your whole net worth, and the phone
  left out even the fixed assets. Every net-worth figure — the dashboard
  headline and chart, the phone, and the FIRE numbers on Plan — now prices
  those holdings the way Investments does, and the chart's history moves with
  each day's close rather than holding today's price flat.

## [0.16.2] — 2026-11-24

### Fixed

- **The net-worth chart stops sawtoothing.** Balances are recorded per bank
  connection as each one syncs, and the chart summed whatever was recorded for
  each day — so on any day one connection didn't sync, that account's whole
  balance fell out of the total and the line dropped $10K+ before jumping back.
  Each account now carries its last known balance across days it didn't
  report (and stops counting after its final one, so a closed account doesn't
  linger). The same fix applies to the report, FIRE history, and the phone's
  net-worth and investment sparklines.

## [0.16.1] — 2026-11-19

### Fixed

- **The phone shows whole months of transactions.** The desktop sent the forty
  most recent rows, so the companion could never show a full month. It now
  sends every transaction from the first day of last month, and Activity has a
  this month / last month switch whose totals and filters follow the month in
  view. Needs the companion on a matching build; an older one keeps showing the
  recent forty.
- **Manual holdings no longer drop off the phone.** A holding entered with a
  ticker (BTC-USD, a wallet's SOL-USD) is valued as quantity × a quote, and a
  single failed price lookup used to remove it from the published summary until
  the next good one. The desktop now falls back to the last price it got.

## [0.16.0] — 2026-11-17

The phone catches up with the desktop. The companion is redrawn in the same
statement layout as 0.15, it moves the portfolio with the market between syncs,
and both ends now keep each other current on a schedule instead of waiting to be
asked.

**Upgrade note:** the desktop and the companion should be updated together. An
older companion keeps working against this desktop; the new figures (fixed
budgets, live values) appear once the phone is on the new build.

### Added

- **Automatic sync.** Settings → Automatic sync pulls from your banks every 1,
  3, 6, 12 or 24 hours while budgetr is running, then publishes to the phone
  straight away. Off by default: each sync calls Plaid's balance endpoint, which
  some plans bill per call, so the cadence is yours to choose. A bank that is
  down is retried next interval, not every few minutes.
- **The phone refreshes on its own.** Every minute while the app is on screen,
  and through iOS background refresh when it isn't — as often as iOS allows.
- **Live portfolio values on the phone.** Between syncs, holdings follow live
  quotes: the Mac says what each position was worth and at what price, a quote
  says what it costs now. The screen says which quotes, when, and how much of the
  book they cover. Positions with option legs or a fixed value stay as synced,
  and nothing estimated is ever written over the Mac's figures.
- **Fixed budgets reach the phone.** A budget marked as a fixed cost on the
  desktop is judged as paid-or-not on the phone too, and pace is read on
  flexible spending only — the same sentence on both.

### Changed

- **The companion in the statement layout.** Today (was Spending) opens on what
  is left to spend and a sentence that reads it; Activity, Budgets, Holdings and
  Shared follow the same order — one figure, one sentence, then ruled rows.
  Split a bill, the person and bill sheets and Record a payback match.
- **Budgets on the phone** groups Fixed and Flexible, with a tick for today on
  every flexible bar.
- **The native app's spend figures** no longer count transfers or reimbursable
  shares, matching the desktop.

### Fixed

- The release build runs on a supported macOS runner again.

## [0.15.0] — 2026-11-15

Twenty-one pages become nine, and every one of them now opens the same way: one
figure, one sentence that says what it means, then ruled tables on the canvas
instead of a stack of cards.

**Upgrade note:** this release adds a database migration (`0023`, a `fixed`
flag on budgets). The desktop app applies it on launch. A self-hosted install
must run `npm run db:migrate` before `/budgets` will load.

### Changed

- **Nine destinations.** Home, Transactions, Spending, Budgets, Plan and
  Investments, with Accounts, Shared and Settings one rank quieter. Categories,
  Vendors, Insights and Report are views of Spending; Cashflow, Recurring and
  FIRE are tabs of Plan; Goals sit on Budgets; Review is a tab of Transactions;
  Analysis, realized gains and dividends are tabs of Investments. Old addresses
  redirect.
- **The page's name and its tabs live in the top bar.** The date, the 40px
  title and the rule under it are gone, so a page starts with its figure.
- **A slimmer sidebar.** Search, net worth, the six habits, then the three
  occasional places, and a line at the foot saying whether the data is current.
  The per-account list moved to Accounts; the net worth headline links there.
- **Every page reads as a statement.** A hero figure with its cents set
  quieter, a sentence built only from numbers already on the page, and the
  supporting figures on one rule. Tables sit on the canvas under ruled headings.
- **Home** opens on net worth with its trend beside it, then left to spend,
  portfolio and the next bill on one strip, then what needs you and recent
  activity beside budgets and upcoming bills. A board you have customised keeps
  its order; edit mode can reset to the stock layout.
- **Transactions** is a ruled ledger with its filters on the canvas. The detail
  opens as a panel beside the ledger on a wide screen. Possible matches moved to
  the Review tab.
- **Budgets** is one table: a bar with a tick at today, spent, budget, left and
  a status word. A budget figure is edited by clicking it.
- **Accounts** groups by what the money is — cash, investments, cards, loans —
  with a subtotal on each rule and a separate list of connections.
- **Shared** leads with what you are owed, then repayments to confirm, people
  and one activity ledger.
- **Settings** is one ruled page with a section index.
- **Trading tools are off by default.** Markets, Options and Fundamentals
  appear only with Settings → Trading desk switched on.

### Added

- **⌘K.** Every page, tab and desk tool, plus Sync, privacy mode and a
  transaction search, from one field. Also reachable from the sidebar.
- **Fixed budgets.** Mark a budget such as rent as a fixed cost and pace is
  judged on flexible spending only, so a bill that lands on the 1st no longer
  reads as "ahead of pace" for the rest of the month. With nothing marked, the
  page behaves as before.
- **One dialog.** Every modal now closes on Escape, keeps focus inside and
  returns it afterwards.

### Removed

- Custom dashboards other than Home.

## [0.12.0] — 2026-08-17

The companion phone stops being read-only. It gains a Shared tab, the ability to
split a bill, and — through the Mac rather than on its own — receipt scanning.
Alongside that, the receipt splitter shipped in 0.11.0 is fixed for people who
installed it from the DMG rather than running it from source.

**Upgrade note:** the sync contract goes to version 2, so the desktop app and the
companion must be updated together. An older companion against this desktop will
show "Update required" until it is rebuilt.

### Added

- **A Shared tab on the phone.** It leads with one number — what you're owed —
  because that's the only question it exists to answer. Below it: everyone's
  balance, the recent bills behind them, and the settlement suggestions the
  desktop already computes. Those suggestions are the reason this belongs on a
  phone at all: budgetr spots that a Venmo inflow matches an outstanding share,
  and the moment you want to confirm that is the moment it lands, not next time
  you sit at a desk.
- **Split a bill from the phone.** On the transaction, in the Activity tab,
  because that's where the bill is. Same interaction as the desktop — pick whose
  turn it is once, then tap down the receipt — which was always a touch gesture
  and only happened to ship on a Mac first.
- **Scan a receipt with the phone's camera, and the Mac reads it.** Expo Go
  cannot load a text recognizer, and the Mac already has one wired. So the photo
  travels up, sealed in the same end-to-end encrypted envelope as every other
  edit, and the parsed lines come back on the next sync. This is a weaker claim
  than the desktop's, where a receipt photo never leaves the machine, and the app
  says the weaker one: *encrypted end to end, the relay can't see it* — not
  *nothing is uploaded*. Typing the lines in never depends on the round trip.
- **Contract v2** carries people, shared bills and settlement suggestions down,
  and split / settle / scan operations up. Splits travel as resolved cents rather
  than a mode plus inputs, because the allocator now lives in the shared package:
  two devices showing the same bill a cent apart is the kind of bug nobody
  reports and everybody quietly stops trusting.

### Changed

- **The phone's landing screen says how old its numbers are.** Spending was the
  only screen without a sync signal — the other three have one — and it is the
  screen the app opens on, where a stale month-to-date figure reads as today's.
- **Alerts on the phone are stated, not dotted.** A 6px dot on an unlabelled
  wallet glyph is not a way to tell someone a bank connection has been dead for
  seven weeks. Net worth comes out from behind that same glyph and onto the page.
- **Every truncated list on the phone says so.** Activity presented a 40-item
  window as "your activity", with no older and no search; Budgets listed
  transactions from that same window while the figure above them covered the
  whole month. Activity also groups by day now, and filters.
- **Download downloads.** The marketing CTA pointed at the GitHub releases
  listing, which hands a visitor five files and asks them to pick. It now points
  at the DMG.
- **The trial-ended screen leads with buying**, at the price, rather than putting
  a key-entry form first — someone whose trial just ended rarely has a key in a
  drawer.

### Fixed

- **Receipt scanning didn't work in the packaged app.** It looked for its Swift
  source relative to the working directory and compiled it on demand; in a DMG
  install that file isn't there, and compiling Swift needs the Xcode command line
  tools that most people don't have. The helper is now compiled when the release
  is built and shipped inside the app.
- **Tax and tip refused decimal points.** The field stored the parsed number and
  re-rendered it, so typing "6." became "6" and ate the point.
- A raw file input rendered its own "No file chosen" in the middle of the split
  screen's empty state.

## [0.11.0] — 2026-08-17

Two pieces of work and three fixes. Bill splitting finally does the thing it was
always supposed to do — photograph the receipt, tap who ate what — and the
Portfolio desk stops describing your holdings and starts answering the question
you opened it with. The receipt scanner is built entirely on-device, because
shipping one that uploaded your receipts would have quietly retired the promise
printed on every page of this app.

### Added

- **Split a bill by item, from a photograph.** A fourth mode on the bill
  splitter: scan the receipt, and each line is listed with a tap-target for
  whoever ate it. One gesture does the whole job — pick whose turn it is, then
  tap down the receipt — because people claim their own food, and hunting for
  one person's chip on every row is what a grid turns into with three people and
  ten lines. A shared plate is just everyone at weight 1, so there's no
  shared-vs-individual switch to explain; uneven portions ("I had two of the
  three buns") sit behind a per-line control.
- **Nothing is uploaded.** Recognition runs through Apple's Vision framework on
  this machine, via a small Swift helper compiled on first use — no model, no API
  key, no network call. Parsing is rule-based: two-column observations are
  grouped into visual rows by vertical overlap, quantities and per-unit prices
  are read off the line, and unpriced options are attached to the item above. A
  bracketed price is a modifier upcharge rather than a new line, which is the
  difference between a $77 subtotal and an $83 one. Where on-device recognition
  isn't available the editor falls back to typing the lines in.
- **Tax and tip follow the food.** They're never assignable, and they prorate by
  what each person actually ate — order the $48 ramen and you carry more of the
  tax than someone who shared the $13 plate. Every stage allocates whole cents by
  largest remainder, so three-way splits land on the total exactly rather than a
  penny off.
- **The receipt outranks a charge that hasn't caught up.** A $90.00 check
  authorised at $83.64 is a tip still settling, not a bad scan, so the split
  follows the paper and says why. The reverse — a receipt short of the charge —
  is a tip tapped on the terminal after printing, and folds into the tip field
  automatically. Whichever document was written last wins.
- **Disconnect a linked institution.** Connecting a bank was one click;
  disconnecting one was a SQL statement, which sits badly with an app whose whole
  argument is that the data is yours. Revokes at Plaid first — once the row is
  gone the access token is too, and the link would live on upstream, still
  billable — then deletes locally, and doesn't let a Plaid failure trap rows in
  the database. Type-to-confirm, with the reversible hide toggle offered
  alongside, since that's what most people reaching for it actually want.

### Changed

- **The Portfolio desk leads with how you're doing, not what you hold.** Market
  value rises whenever you deposit, so it can't answer the question; it drops to
  a tile. In its place: the time-weighted return against the benchmark, in
  percentage *points*, over the longest window with data. Every figure was
  already computed on each page load and rendered only as a buried table row.
- **The holdings table is grouped by what a row actually is** — funds, stocks,
  crypto, options, cash — each with a subtotal, weight and P&L. Sorting is on
  magnitude, so a short-dominant spread worth −$1,538 stops filing below $2.27 of
  dust; those rows now say `liability`. The sub-1% tail folds into one line with
  its subtotal, and three `CUR:USD` balances merge into the one cash row they
  always were.
- **The options desk moved to the options desk.** An expiration calendar, payoff
  cards, a Greeks table and full option chains were rendering inline for
  positions worth 0.1% of the portfolio, while `/investments/options` already
  showed the identical panel. What's left is a three-number summary that leads
  with the only urgent thing — legs expiring inside a week. The Portfolio page
  went from 1.61 MB and 1.55s to 1.01 MB and 0.22s, and stopped re-fetching a
  7.3 MB option chain on every single render.
- **One allocation panel instead of two that disagreed.** Asset class said cash
  11.3%, sector said 12.5%, both labelled with the same total and nothing on the
  page able to explain the difference. Asset class, sector and region are now
  tabs of one card.
- **Dividends count payers that pay.** Four of "28 payers" last paid in 2024 and
  showed `$0.00 ×0` — history, not income. They move behind a toggle, each payer
  carries a share bar, and the ex-dividend calendar renders only when there are
  dates. An empty state that appears on every load is a permanent fixture, not an
  empty state.
- **The mark on the web is the app's own.** The logo was a `₿` glyph, which reads
  as "Bitcoin app" and matched nothing you'd already seen — the Dock icon, the
  DMG, the favicon and the install prompt all show the italic serif `b.`

### Fixed

- **The live demo was returning 500 on every dashboard route.** Migration 0021
  added `recurring_streams.user_label`; the DDL bundled for the demo's in-memory
  database was never regenerated, so seeding threw during the instrumentation
  hook and took the server start down with it.
- **Never render a computed zero as a measurement.** Before quotes arrived, day
  change summed to a confident `+$0.00 · 0% of value has a live quote` —
  indistinguishable from a flat market. It now says it's still pricing. The
  no-cost-basis caveat, which silently qualifies two headline numbers, is stated
  outright rather than left in tile fine print.
- The Accounts page grouped by institution *name*, so two links to the same bank
  merged into one card — and, once disconnect existed, one delete button that
  couldn't say which connection it meant.

## [0.10.0] — 2026-08-15

The release is mostly about one thing: pages that say how much they know. The
arithmetic on these screens was never wrong, but a correct number presented
without its provenance is worse than an obvious error, because you act on it.
A stalled sync, a bank disconnected since June, a list capped at 500 of 817
entries — all of it rendered with total confidence. Every page now qualifies
its own figures. Alongside that, the two heaviest pages were measured and cut,
and the LEAPS desk lands as the release's one new tool.

### Added

- **LEAPS desk — one long-dated call against 100 shares.** A new tool on the
  Options desk that answers the stock-replacement question with arithmetic
  rather than vibes: what the contract costs against the shares, how much
  capital it frees, how much exposure it actually buys, and what the leverage
  costs per year. The comparison credits both sides properly — dividends to the
  shares, interest to the cash the call doesn't tie up — because omitting those
  is what makes LEAPS look worse than they are on a plain payoff chart.
- Two facts fall out of the maths and are stated outright rather than left for
  the reader to infer from a chart: above the strike both positions gain a
  dollar per dollar, so the call trails (or beats) the shares by a **fixed**
  amount however far the stock runs — there is no upside crossover, and
  leverage shows up in return on capital, not in dollars. And there is a price
  below which the call wins, because its loss stops at the premium while the
  shares keep falling.
- The strike ladder carries an **implied borrow rate** — the annualised cost of
  controlling the shares through the option, quoted against the capital freed —
  which is directly comparable to a margin rate. It's blank out of the money,
  where the call isn't standing in for the shares and the number would flatter
  a lottery ticket. A delta-weighted **cost per unit of exposure** ranks every
  strike on one scale instead.
- **Every page says how current its numbers are.** Three shared primitives —
  how old the ledger is, whether a reporting period can be honestly reported,
  and the three health detectors that actually fire (broken connection, stale
  sync, unreviewed backlog) — wired through Overview, Review, Budgets, Cashflow
  and Insights. Review falls back to the last complete month and says so;
  Budgets always fell back silently and now admits which month and why;
  Cashflow stamps the balance's age wherever it appears. The alerts are not
  dismissible, because permanently hiding "Chase is disconnected" would restore
  the exact silence they exist to break. A period is measured against its end
  **or today, whichever is sooner**, so an unfinished current month isn't
  mistaken for a gap.
- **Broken and stale bank connections are surfaced.** Chase had been in an
  error state for 47 days with its balance rendering exactly like six healthy
  institutions. A chip on each institution header, a banner for the worst
  problem, and the full list in Settings. Health keys off the last actual
  refresh rather than the last *attempt* — a failed sync still stamps the item,
  so a broken connection otherwise looks freshly synced. Known Plaid error
  codes get copy in the user's terms and say whether re-linking is really the
  remedy.
- **Transactions states its cap honestly and totals what's in view.** The
  header read "500 most recent entries", which parses as a total when it's a
  ceiling — there are 817. It now reads "817 entries · Mar 26 – Aug 12 ·
  showing 500 most recent", with out/in totals aggregated over every match
  rather than the capped slice. Transfers are split out rather than netted
  away, and those rows dim their amount: a $2,145 move between your own
  accounts had been rendering as the largest purchase on the page.
- **Categories ranks by spend and compares it to normal.** Each category's
  recent window sits beside its own trailing average, so a genuinely quiet
  quarter doesn't get flagged for an ordinary month. Dormant categories
  collapse into one expandable line instead of padding the list with dashes,
  and the headline names the most interesting mover — filtered to changes over
  15% on categories worth at least 5% of the total, so noise on a $2 category
  can't win the sentence.
- **Budgets shows the ratio.** "$1,037.73 of $300.00" makes the reader do the
  division; "346%" is the judgement itself. Unbudgeted chips now say "$8.00
  spent", since a bare amount reads equally as a budget or as a spend.
- **Recurring splits overdue from upcoming, normalises to monthly, and lets
  you name a stream.** Streams with a date in the past move to their own
  "Awaiting confirmation" section with a days-late chip — worded *unconfirmed*
  rather than *missed*, because Plaid predicts the date and a stale sync
  produces overdue rows that are entirely expected. Mixed frequencies normalise
  using 52/12 and 26/12 rather than 4 and 2, so a $20 weekly subscription is
  $86.67 a month rather than $80. Streams Plaid names no merchant for can be
  labelled by hand (migration 0021), and the label carries through to Cashflow
  and the Overview bills widget.
- **Vendors ranks merchants first and folds money movement into its own list.**
  The top three rows were card payments and brokerage transfers — bank plumbing
  ranked above every real merchant. Rows are now classified by where the
  majority of their spend sits, so a merchant with one stray transfer stays a
  merchant. The page leads with merchant spend and the most frequent merchant,
  since 151 Walmart visits is a more actionable fact than the $1,054 it adds
  up to.
- **A social-share card.** OpenGraph and Twitter `summary_large_image`
  metadata plus the 1200×630 card, so a shared budgetr.dev link renders richly.

### Changed

- **The vendor page no longer ships the vendor list once per row.** Every row
  rendered a merge button holding the entire rest of the vendor list — at 293
  vendors, 86,100 serialized candidates crossing the server/client boundary on
  every navigation, growing as N². The list crosses once through a context and
  the buttons read from there, with suggestions ranked lazily on dialog open.
  Payload 5,055 KB → 1,186 KB, render 0.45–0.62s → ~0.054s, growth O(N²) → O(N).
- **The IV snapshot table is bounded and the database maintains itself.**
  `option_iv_snapshots` had a read window but no delete — 208k rows, 29 MB of a
  31 MB database, only the last 30 days ever readable. Capture prunes past a
  35-day retention window (a 5-day margin so a timezone edge can't drop a day
  still on screen), throttled to once a day. Startup runs prune, WAL checkpoint,
  `PRAGMA optimize`, and vacuums only when the freelist is ≥20% of the file;
  every step is guarded, since maintenance failing is not a reason to refuse to
  boot.
- **The IV capture is off the response path.** Both desk routes wrote a
  few-thousand-row upsert synchronously during render, so every visit waited on
  a write it mostly didn't need. It now runs after the response is sent.
  /chain 1.99s → ~0.94–1.04s warm, /vol 1.39s → ~1.12–1.31s. The residual is
  the live chain fetch, not the write.
- **Price series are downsampled at the client boundary.** A full twelve months
  of daily history crossed to the client so a 60px sparkline could draw it,
  each close arriving as float32 widened to full double precision — fourteen
  characters of noise per point. Thinned to 130 points and rounded to cents,
  both endpoints always preserved. Valuation, the value curve and the TWR index
  still use the raw server-side series. Price points 5,726 → 2,730, 299 KB →
  113 KB (−62%), page weight −11%.

### Fixed

- **The LEAPS view is usable, and no longer quotes a crossover that isn't one.**
  AAPL lists 393 calls beyond a year and the first cut put every one in a pill
  picker *and* a table — a ~19,000px page fronted by 400 buttons. Now scoped
  the way the decision is made: pick an expiry, then a strike, defaulting to
  the ones behaving like the shares. 19,461px → 1,874px. Separately, when
  interest on the freed capital exceeds time value and dividends, the
  break-even root lands above the strike and the page printed a flat
  contradiction; that case is the call winning everywhere, and it now says so.
- **A mangled PEM signing key is repaired rather than fatal.** Env UIs collapse
  PEM line breaks, leaving the key on one line, which OpenSSL can't parse —
  license minting threw `DECODER routines::unsupported` after the signature
  check had already passed. The key is now un-escaped and re-wrapped from the
  base64 body between the markers.
- **The demo database is shared across module layers.** Next instantiates the
  module once per bundle layer, so an in-memory demo DB gave each layer its own
  empty copy: instrumentation seeded one while pages queried another. Any route
  reached by clicking rather than loading could come back blank until a manual
  refresh. Every layer now points at one temp file per process.

## [0.9.0] — 2026-08-01

### Added

- **The options module builds strategies like OptionStrat.** One-click templates
  — long call/put, vertical debit/credit spreads, straddle, strangle, iron
  condor, iron butterfly, call butterfly — pick their strikes off the live chain
  relative to spot, and a structure with no room for its wings is disabled in
  the picker rather than offered and then failing. The payoff diagram overlays a
  dashed "value now" curve over the solid expiry line, Black-Scholes-priced at
  any date with a slider to scrub from today to expiry, and a price × date P/L
  heatmap colours jade→coral with spot and breakeven marked. Net Γ joins the
  position greeks. The engine is pure and unit-tested against put-call parity,
  and every analytic runs through the shared safety panel, so the ranked
  suggestions get the same treatment as a hand-built position.
- **Readouts follow the cursor.** Hovering the payoff diagram raises a crosshair
  with the underlying price, P&L at expiry and — when the curve is shown — P&L
  at today's value. The heatmap highlights the cell under the cursor and prints
  its exact price · date · P&L above the grid, switchable between P/L in dollars
  and P/L as a percentage of capital. The grid itself is behind a toggle so the
  safety panel stays compact.
- **Dashboard widgets have range and order controls.** Widgets already stored a
  config that nothing could change, so the defaults were effectively hardcoded.
  Cashflow now takes 3/6/12/24 months; spend-by-category and top-vendors take
  7d/30d/90d/1y, with ordering by amount, count or name, and top-vendors also
  takes 5/8/12 rows. The pills sit in read mode rather than behind the Edit
  toggle — changing a window is exploring your data, not rearranging your board
  — and each choice persists per widget, merged over the stored config so one
  control can't clobber another's key.
- **The companion app can be explored without a Mac.** "Look around with sample
  data" on the pairing screen fills every screen and both widget families with a
  fabricated but contract-valid summary, so the app can be evaluated by someone
  who has nothing to pair with — an App Review tester, or you, before setting up
  a desktop. Nothing is persisted and nothing can reach the relay; a permanent
  brass ribbon marks the data as invented, and tapping it leaves.
- Marketing has a video series bible and four scripts (flagship long-form, two
  shorts, and a download-to-first-dashboard walkthrough), written against the
  existing onboarding copy so the video and the product can't disagree.

### Changed

- **One brand mark everywhere.** The marks had drifted: the browser tab on the
  marketing site still showed the stock Next triangle, mobile shipped a green
  line-chart glyph, and the Android adaptive layers were untouched scaffold art.
  A single script now derives every icon from the canonical serif "b." —
  flattening alpha for iOS, which rejects it, and insetting the bare glyph for
  Android, which composites foreground over background before masking.
- **The sync banner only speaks when spoken to.** It announced "synced Xm ago"
  permanently, including after background syncs nobody asked for. The
  confirmation now shows for four seconds after a pull-to-refresh or an explicit
  Sync now. Errors, stale data and queued edits still show unconditionally —
  those are states you need, not confirmations.
- Ordering on a widget re-sorts the rows the query already returned rather than
  pushing the sort into SQL: the query picks the top N by amount, and re-sorting
  that slice is what the control means. Sorting inside the query would silently
  swap which rows appear.
- The volatility surface drew its axis labels in a hardcoded system mono — the
  one chart not set in Spline Sans Mono. It now resolves the font off the
  element, rejecting an unresolved var, since an invalid canvas font assignment
  keeps the previous font instead of erroring.
- Widget category bars drop the overspend dot; the amount beside the row already
  answers the question.
- README no longer documents the unverified-developer `xattr` workaround — the
  DMG has been signed and notarized since v0.8.0 and opens on a double-click.

### Fixed

- **Every new install's Insights page was empty.** Seeded `recurring_streams`
  rows were written with their average and latest amounts set to the same
  hardcoded value, and the price-creep detector fires on `last >= avg * 1.15` —
  so with the two always equal it was structurally unable to fire. Streams are
  now derived from the charges actually written, so a subscription raised
  partway through the window carries a genuine gap and the two can't drift apart
  again. Real syncs were never affected.
- **Demo history was too short for the views that read a year.** Transactions
  spanned 90 days and balance snapshots 180, so Review's this-year/last-year
  tabs, the trailing-year spend heatmap and the 12-month category charts all
  rendered against a quarter of a year. One knob now covers 400 days, with
  discretionary spend drifting across the window so the year-scale charts have a
  trend to show.

## [0.8.0] — 2026-07-27

### Added

- **Spending is the companion app's first screen.** Replaces Overview with a
  single-screen, no-scroll view of where the month went: a month-to-date hero
  with a like-for-like comparison against the same span of last month, one chart
  slot that switches between daily bars / cumulative-vs-pace / a category donut,
  and a grid of category tiles you tap into for that category's budget, day-by-day
  chart and transactions. Net worth, accounts and alerts moved behind the wallet
  chip; Settings stays behind the gear.
- **Five new Home and Lock Screen widgets**, joining net worth and budget pace:
  ranked top categories (small + medium), a category-mix donut (medium), this
  week's spending against last week (small), a month-at-a-glance large widget
  combining hero, pace and categories, and a Lock Screen pair — a budget-used
  ring (circular) and left-to-spend (rectangular).
- The widget payload now carries per-category month totals, a 7-day series and
  the prior-month comparison. It derives them with the same helpers the Spending
  screen uses, so a widget can't disagree with the app beside it. Every new field
  is optional, so an older app build shows an empty state rather than a zero.

### Changed

- **Budget pace widget is full-bleed.** The chart now runs corner to corner with
  the readout overlaid inside it, and its x-axis spans the days elapsed rather
  than the whole month, so the spend line reaches the trailing edge instead of
  stopping partway across.
- Companion app version is now 1.1.0. Its `runtimeVersion` follows `appVersion`,
  so this bump keeps OTA JS updates off binaries built before the widget
  extension existed.

### Fixed

- **Widgets never worked in any build.** The `ExtensionStorage` native module
  that writes the App Group payload declares `ios 16.4`, but the app's
  deployment target was Expo's default 15.1 — and Expo's autolinking *silently
  skips* a pod whose platform the target doesn't support. Every build shipped the
  widget extension with no way for the app to feed it, and the app could only
  report "unavailable in this build". Added `expo-build-properties` with
  `ios.deploymentTarget: 16.4`; verified `pod install` now installs
  `ExtensionStorage` and links it into the app target.
- **Wheel calculator mis-grouped same-direction option legs.** Two or more legs
  sharing an expiry and right that all point the same way (e.g. two cash-secured
  puts at different strikes) were folded into a generic "combo", which hid them
  from every per-leg risk consumer — wheel collateral and uncovered-call counts
  zeroed out. Only a group holding both a long and a short is a combined
  structure now; a same-direction group emits each leg as its own single.

## [0.7.2] — 2026-07-24

### Fixed

- **Onboarding keys flow could crash.** The keys form and the demo-teardown step
  awaited Server Actions with no error handling, so a thrown action (e.g. a
  failed encrypt/DB write, a dropped connection) took down the whole flow. The
  actions now return errors instead of throwing, and the form/modal surface them
  inline and keep working.
- **Overview layout was wiped on the demo→real switch.** Clearing the demo data
  (`wipeFinancialData`) deleted every dashboard, including the reserved Overview
  board — throwing away a customized landing layout. The reserved Overview board
  and its widgets are now preserved; only custom dashboards are cleared.

## [0.7.1] — 2026-07-24

### Fixed

- **First-run crash on the desktop app** — demo seeding could throw a UNIQUE
  constraint on `balance_snapshots` (and take down the whole app with "a server
  error occurred") whenever the seeded date window spanned a daylight-saving
  spring-forward. The demo date helper now does its day math in UTC to match its
  UTC formatting, so two adjacent days can no longer collapse onto one date.

## [0.7.0] — 2026-07-24

### Added

- **Customizable Overview** — the landing screen is now the same editable,
  drag-to-reorder widget grid as a custom dashboard. Choose what you see and how
  it's arranged. Reserved, undeletable "Overview" board seeded on first run.
- **Overview widgets** — net-worth hero, spending review (this month vs last with
  the biggest movers, folding in the standalone Review), review queue, recent
  activity, and upcoming bills, alongside the existing chart widgets.
- **Free trial + licensing** — a 14-day free trial, then an offline
  Ed25519-signed license key verified locally (no phone-home). Enforced across the
  self-hosted web app and the desktop app by one shared guard, with an in-app
  activation panel in Settings. Self-hosters can opt out with
  `BUDGETR_LICENSE_DISABLED=1`.
- **Investments tab bar** — Portfolio and Analysis now share a segmented control,
  so Analysis reads as part of the Investments group.

### Changed

- **Benchmark comparison is now time-weighted** — the portfolio-vs-SPY/QQQ figure
  backs out deposits/withdrawals, so adding cash no longer inflates measured
  return. The standalone market-value line is unchanged.
- Sidebar highlights the single most-specific route, so exactly one nav item is
  active (fixes Analysis/Investments both lighting up).
- Various mobile companion UI updates.

### Fixed

- **Demo data no longer needs a refresh** — the example dataset seeds at server
  cold start (in `instrumentation.register()`) instead of racing parallel page
  renders, so pages no longer render blank on first load.

[0.12.0]: https://github.com/kGeee/budgetr/releases/tag/v0.12.0
[0.11.0]: https://github.com/kGeee/budgetr/releases/tag/v0.11.0
[0.10.0]: https://github.com/kGeee/budgetr/releases/tag/v0.10.0
[0.9.0]: https://github.com/kGeee/budgetr/releases/tag/v0.9.0
[0.8.0]: https://github.com/kGeee/budgetr/releases/tag/v0.8.0
[0.7.2]: https://github.com/kGeee/budgetr/releases/tag/v0.7.2
[0.7.1]: https://github.com/kGeee/budgetr/releases/tag/v0.7.1
[0.7.0]: https://github.com/kGeee/budgetr/releases/tag/v0.7.0

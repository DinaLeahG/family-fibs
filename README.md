# Family Fibs

A family bluffing game for the party: teams write fake answers to questions about the family, then vote for the one they think is real.

## How a round works

1. The question shows on the big screen (host page). Each team types a fake answer on its phone.
2. When the host locks answers, or every team is in, a 10-second countdown runs, then voting opens.
3. Teams pick the answer they think is real (the same lettered tiles show on the big screen). Votes close with the same countdown.
4. The reveal: each fake gets stamped with who wrote it and who fell for it, then the truth.

**Points:** 10 for every team your fib fools (the point of the game!), 5 for finding the truth.

**Same answers:** a team that types the real answer gets the 5 truth points right away, can't change its answer, and skips voting (its answer is never shown as a choice). Fibs that match another team's (ignoring capitals and punctuation) show as one choice, and every team that wrote it gets the 10 points when someone picks it.

**House fibs:** each question line can carry the host's own fakes: `question | real answer | fake | fake | fake` (or tab-separated columns from a spreadsheet). Number answers ("4", "4 bones", "1998") get nearby numbers filled in automatically, and the host page warns about questions with fewer than 3 fakes. During voting, just enough house fibs are mixed in that every voting team sees at least 4 choices (a team never sees its own fib). Picking one scores nothing, and the reveal marks it "🏠 House fib".

At the end, two awards (Truth Detective: most truths picked · Fib of the Night: most fibs picked by others) and a podium.

Music and sound effects play on the host screen only (toggle in the header). They are generated in the browser, so there are no audio files.

## Project structure

| Path | What it is |
|---|---|
| `index.html` | Team page: join with the game code and an icon, answer, vote, see the reveal |
| `host.html` | Host page (the big screen): create a game, run each round, the ceremony |
| `common.js` | Shared code: Supabase calls, live sync, countdown, shared views, ceremony |
| `sound.js` | Music and sound effects (Web Audio) |
| `styles.css`, `config.js` | Styles, Supabase settings |
| `supabase/schema.sql` | Database tables and game functions (run in the Supabase SQL Editor; re-running deletes all games) |

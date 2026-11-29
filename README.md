# Family Fibs

A family bluffing game for the party: teams write fake answers to questions about the family, then vote for the one they think is real.

## Project structure

| Path | What it is |
|---|---|
| `index.html` | Team page: join with the game code, answer, vote, see the reveal |
| `host.html` | Host page: create a game with questions, run each round |
| `common.js`, `styles.css`, `config.js` | Shared code, styles, Supabase settings |
| `supabase/schema.sql` | Database tables and game functions (run once in the Supabase SQL Editor) |

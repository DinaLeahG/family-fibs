// Shared by the team page (index.html) and the host page (host.html).
window.Fibs = (function () {
  "use strict";
  const cfg = window.FAMILY_FIBS_CONFIG || {};
  const sb = window.supabase.createClient(cfg.supabaseUrl, cfg.supabaseAnonKey, { auth: { persistSession: false } });

  // Keep in sync with fib_icons() in supabase/schema.sql.
  const ICONS = ["🦊", "🐼", "🐸", "🦁", "🐯", "🐨", "🐵", "🦄", "🐙", "🦖", "🐝", "🦉",
                 "🐧", "🐢", "🦩", "🐳", "🍕", "🌮", "🍩", "🦋", "🚀", "🎸", "👑", "🔥"];

  const $ = (id) => document.getElementById(id);
  const esc = (v) => String(v == null ? "" : v).replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]));
  const plural = (n, word) => `${n} ${word}${n === 1 ? "" : "s"}`;

  async function rpc(fn, args) {
    const { data, error } = await sb.rpc(fn, args);
    if (error) throw new Error(error.message);
    return data;
  }

  function store(key, value) {
    try { value == null ? localStorage.removeItem(key) : localStorage.setItem(key, JSON.stringify(value)); } catch (e) {}
  }
  function recall(key) {
    try { return JSON.parse(localStorage.getItem(key)); } catch (e) { return null; }
  }

  let toastTimer = null;
  function toast(text, kind) {
    const el = $("toast");
    el.textContent = text;
    el.className = "toast show " + (kind || "");
    clearTimeout(toastTimer);
    toastTimer = setTimeout(() => { el.className = "toast"; }, 4000);
  }

  // ---------- countdown ----------
  // The server sends how many ms are left; every [data-clock] element shows it.
  const clock = { end: null, total: 10000, sec: null, onSecond: null, onZero: null };

  function setClock(ms) {
    if (ms == null) { clock.end = null; clock.sec = null; paintClock(); return; }
    const end = performance.now() + ms;
    if (clock.end == null || Math.abs(end - clock.end) > 500) clock.end = end;
  }
  function paintClock() {
    const els = document.querySelectorAll("[data-clock]");
    if (clock.end == null) { els.forEach((e) => { e.hidden = true; }); return; }
    const left = Math.max(0, clock.end - performance.now());
    const sec = Math.ceil(left / 1000);
    els.forEach((e) => {
      e.hidden = false;
      e.style.setProperty("--p", (left / clock.total).toFixed(4));
      e.classList.toggle("hot", sec <= 3);
      const n = e.querySelector(".clock-num");
      if (n.textContent !== String(sec)) n.textContent = sec;
    });
    if (sec !== clock.sec) {
      clock.sec = sec;
      if (clock.onSecond) clock.onSecond(sec);
      if (sec === 0 && clock.onZero) clock.onZero();
    }
  }
  (function frame() { if (clock.end != null) paintClock(); requestAnimationFrame(frame); })();

  // Keep a screen in sync with the game. Any screen that changes something
  // "pokes" the room so everyone refreshes at once; polling is the fallback.
  function watch(code, key, onState) {
    let last = null, busy = false, again = false;
    async function refresh() {
      if (busy) { again = true; return; }
      busy = true;
      try {
        const state = await rpc("fib_state", { p_code: code, p_key: key });
        setClock(state && state.remaining_ms != null ? state.remaining_ms : null);
        const json = JSON.stringify(state, (k, v) => (k === "remaining_ms" ? undefined : v));
        $("offline").hidden = true;
        if (json !== last) { last = json; onState(state); }
      } catch (e) {
        console.error(e);
        $("offline").hidden = false;
      } finally {
        busy = false;
        if (again) { again = false; refresh(); }
      }
    }
    // When the countdown runs out, ask the server right away (that also moves the game on).
    clock.onZero = () => { setTimeout(refresh, 150); setTimeout(refresh, 1200); };
    const channel = sb.channel("fibs-" + code.toUpperCase())
      .on("broadcast", { event: "poke" }, refresh)
      .subscribe();
    setInterval(refresh, 2500);
    document.addEventListener("visibilitychange", () => { if (!document.hidden) refresh(); });
    refresh();
    return {
      refresh,
      poke() {
        channel.send({ type: "broadcast", event: "poke", payload: {} }).catch(() => {});
        refresh();
      }
    };
  }

  // ---------- shared views ----------

  function questionHead(s) {
    return `<div class="qnum">${s.game.number} / ${s.game.total}</div>
      <h2 class="prompt">${esc(s.question.prompt)}</h2>`;
  }

  // Lettered answer tiles. Letters and colours match on every screen.
  function tiles(choices, o) {
    o = o || {};
    const tag = o.buttons ? "button" : "div";
    return `<div class="tiles ${o.picked ? "dim" : ""}">` + choices.map((c) =>
      `<${tag} ${o.buttons ? `type="button" data-choice="${esc(c.id)}"` : ""} class="tile c${(c.n - 1) % 5} ${o.picked === c.id ? "picked" : ""}">
        <span class="letter">${String.fromCharCode(64 + c.n)}</span><span class="tile-text">${esc(c.text)}</span></${tag}>`).join("") + "</div>";
  }

  // Reveal: each card pops in, then who fell for it, then the FIB / TRUTH stamp.
  // The reveal order, built to stay readable with many teams:
  //   1. every fib nobody picked, together in one quick "No takers" strip
  //   2. fibs that fooled someone, one at a time (fewest votes first, building up)
  //   3. the truth, last
  // Each item gets d = seconds after the reveal starts; total = when everything is shown.
  function revealPlan(reveal) {
    const missed = reveal.filter((c) => !c.truth && !c.voters.length);
    const hits = reveal.filter((c) => !c.truth && c.voters.length);
    const truth = reveal.find((c) => c.truth);
    const step = hits.length <= 4 ? 2.4 : Math.max(1.3, 10 / hits.length);
    const items = [];
    let t = 0;
    if (missed.length) { items.push({ kind: "missed", list: missed, d: 0 }); t = 1.6; }
    hits.forEach((c) => { items.push({ kind: "hit", c, d: t }); t += step; });
    const truthAt = hits.length ? t - step + 2.2 : t;
    if (truth) items.push({ kind: "truth", c: truth, d: truthAt });
    return { items, hits: hits.length, total: truthAt + 1.8 };
  }
  const revealTiming = (reveal) => revealPlan(reveal);

  // Who picked it: just the teams' icons (hover for the name), so cards stay clean even with many teams.
  function voterRow(voters) {
    if (!voters.length) return '<span class="muted">No takers</span>';
    return `<span class="vicons">${voters.map((v) => `<span title="${esc(v.name)}" aria-label="${esc(v.name)}">${esc(v.icon)}</span>`).join("")}</span>`;
  }

  // Who wrote it: "🐨 Koalas", or "🐨 Koalas & 🦊 Foxes" when teams wrote the same fib.
  const byline = (authors) => authors.map((a) => `${esc(a.icon)} ${esc(a.name)}`).join(" &amp; ");
  // House fibs (the host's fakes, added to make up 4 choices) have no team behind them.
  const writer = (c) => (c.house ? "🏠 House fib" : byline(c.authors));

  function revealList(s) {
    const plan = revealPlan(s.reveal), pts = s.points || { truth: 5, fool: 10 };
    const card = (c, d) => {
      // The owner of each fib, big and clear: "Fib by 🐨 Koalas · +50". Shared fibs pay every writer.
      const each = c.authors.length > 1 ? " each" : "";
      const stamp = c.truth
        ? `★ The truth${c.voters.length || c.authors.length ? ` <span class="rv-pts">+${pts.truth} each</span>` : ""}`
        : c.house ? `<span class="rv-owner">🏠 House fib</span>`
        : `Fib by <span class="rv-owner">${byline(c.authors)}</span> <span class="rv-pts">+${c.voters.length * pts.fool}${each}</span>`;
      // Teams that typed the real answer get a shout-out on the truth card.
      const knew = c.truth && c.authors.length ? `<div class="rv-knew">🎯 Knew it: ${byline(c.authors)}</div>` : "";
      return `<li class="rv ${c.truth ? "truth" : ""}" style="--d:${d.toFixed(2)}s">
        <div class="rv-text">${esc(c.text)}</div>${knew}
        <div class="rv-foot"><div class="rv-voters">${voterRow(c.voters)}</div><div class="rv-stamp">${stamp}</div></div>
      </li>`;
    };
    let html = "";
    plan.items.forEach((it) => {
      if (it.kind === "missed") {
        html += `<div class="rv-missed" style="--d:0s"><span class="rv-missed-label">No takers</span>` +
          it.list.map((c) => `<span class="mchip"><span class="mtext">${esc(c.text)}</span> <span class="mby">${writer(c)}</span></span>`).join("") + "</div>";
      }
    });
    const hits = plan.items.filter((it) => it.kind === "hit");
    if (hits.length) html += `<ol class="reveal ${plan.hits >= 9 ? "cols3" : plan.hits >= 4 ? "cols2" : ""}">${hits.map((it) => card(it.c, it.d)).join("")}</ol>`;
    const truth = plan.items.find((it) => it.kind === "truth");
    if (truth) html += `<ol class="reveal truth-row">${card(truth.c, truth.d)}</ol>`;
    return html;
  }

  // Teams in score order with their place. Ties share a place, and the next score is the next place (1, 1, 2).
  function ranks(teams) {
    let rank = 0, prev = null;
    return teams.map((t) => {
      if (t.score !== prev) { rank++; prev = t.score; }
      return { t, rank };
    });
  }
  function scoreRows(ranked, o) {
    return ranked.map(({ t, rank }) => `<li class="${t.id === o.me ? "me" : ""}">
      <span class="rank">${rank}</span><span class="ticon">${esc(t.icon)}</span><span class="name">${esc(t.name)}</span>
      ${o.gains && t.gained ? `<span class="gain">+${t.gained}</span>` : ""}<span class="score">${t.score}</span></li>`).join("");
  }
  function scoreboard(s, o) {
    o = o || {};
    return `<ol class="scores" style="--d:${o.delay || 0}s">${scoreRows(ranks(s.teams), { me: o.me, gains: true })}</ol>`;
  }

  // ---------- standings between questions ----------
  // Rows start in the old order with the old scores, then the round's points pop and count up,
  // then the rows slide into the new order and show how many places each team moved.
  // o: { big, me, start (seconds before it begins), sound }. Returns a stop function.
  function standings(el, s, o) {
    o = o || {};
    const teams = s.teams, n = teams.length;
    const before = (t) => t.score - t.gained;
    const prev = teams.slice().sort((a, b) => before(b) - before(a) || a.name.toLowerCase().localeCompare(b.name.toLowerCase()));
    const rankMap = (list, score) => {
      const m = new Map();
      let rank = 0, last = null;
      list.forEach((t) => { if (score(t) !== last) { rank++; last = score(t); } m.set(t.id, rank); });
      return m;
    };
    const oldRank = rankMap(prev, before), newRank = rankMap(teams, (t) => t.score);
    const oldIdx = new Map(prev.map((t, i) => [t.id, i])), newIdx = new Map(teams.map((t, i) => [t.id, i]));
    const row = o.big ? (n <= 6 ? 88 : n <= 10 ? 66 : 48) : (n <= 8 ? 52 : 42);
    const stepPx = row + (o.big ? 12 : 6);
    const y = (i) => `translateY(${i * stepPx}px)`;

    el.innerHTML = `<div class="standings ${o.big ? "big" : ""}" style="--row:${row}px;height:${n * stepPx}px">` + teams.map((t) =>
      `<div class="st-row ${t.id === o.me ? "me" : ""}" data-id="${esc(t.id)}" style="transform:${y(oldIdx.get(t.id))}">
        <span class="rank">${oldRank.get(t.id)}</span><span class="ticon">${esc(t.icon)}</span>
        <span class="name">${esc(t.name)}</span><span class="move"></span>
        ${t.gained ? `<span class="gain">+${t.gained}</span>` : ""}<span class="score">${before(t)}</span>
      </div>`).join("") + "</div>";

    const rows = new Map([...el.querySelectorAll(".st-row")].map((r) => [r.dataset.id, r]));
    const timers = [];
    const later = (sec, fn) => timers.push(setTimeout(fn, sec * 1000));
    const t0 = o.start || 0;
    const anyGain = teams.some((t) => t.gained);

    // 1. Points pop and the scores count up.
    later(t0 + 0.9, () => {
      if (anyGain && o.sound) o.sound.pop();
      const startAt = performance.now();
      teams.forEach((t) => { if (t.gained) rows.get(t.id).classList.add("gained"); });
      (function count() {
        const k = Math.min(1, (performance.now() - startAt) / 900);
        teams.forEach((t) => { rows.get(t.id).querySelector(".score").textContent = Math.round(before(t) + t.gained * k); });
        if (k < 1) requestAnimationFrame(count);
      })();
    });
    // 2. Everyone slides into the new order (climbers on top while they pass).
    later(t0 + 2.3, () => {
      if (o.sound && teams.some((t) => oldIdx.get(t.id) !== newIdx.get(t.id))) o.sound.join();
      teams.forEach((t) => {
        const r = rows.get(t.id), moved = oldIdx.get(t.id) - newIdx.get(t.id);
        r.style.zIndex = moved > 0 ? 3 : moved < 0 ? 1 : 2;
        r.style.transform = y(newIdx.get(t.id));
        r.querySelector(".rank").textContent = newRank.get(t.id);
      });
    });
    // 3. Arrows for how far each team moved; the leader lights up.
    later(t0 + 3.6, () => {
      teams.forEach((t, i) => {
        const r = rows.get(t.id), moved = oldRank.get(t.id) - newRank.get(t.id), m = r.querySelector(".move");
        if (moved) { m.textContent = (moved > 0 ? "▲" : "▼") + Math.abs(moved); m.className = "move " + (moved > 0 ? "up" : "down"); }
        r.classList.add("moved");
        if (newRank.get(t.id) === 1 && teams[0].score > 0) r.classList.add("lead");
      });
      if (o.sound && teams[0] && teams[0].score > 0) o.sound.ding();
    });
    return () => timers.forEach(clearTimeout);
  }

  // Team icons. status: show who's in; remove: host × buttons; fresh: ids that just appeared (pop in).
  function teamBubbles(teams, o) {
    o = o || {};
    return teams.map((t) => `<div class="bubble ${o.status ? (t.done ? "in" : "wait") : ""} ${o.fresh && o.fresh.has(t.id) ? "new" : ""} ${t.id === o.me ? "me" : ""}">
      <span class="ticon">${esc(t.icon)}</span><span class="bname">${esc(t.name)}</span>
      ${o.remove ? `<button type="button" class="x" data-remove="${esc(t.id)}" data-name="${esc(t.name)}" aria-label="Remove ${esc(t.name)}">×</button>` : ""}
    </div>`).join("");
  }

  // ---------- ceremony: awards, then the podium ----------

  function awards(s) {
    const t = s.teams, out = [];
    function best(field) {
      const m = Math.max(0, ...t.map((x) => x[field] || 0));
      return m ? { who: t.filter((x) => x[field] === m), n: m } : null;
    }
    // Two awards: the team that picked the truth most, and the team whose fibs got picked most.
    const correct = best("correct"), fooled = best("fooled");
    if (correct) out.push({ emoji: "🔍", title: "Truth Detective", who: correct.who, detail: `Found the truth ${plural(correct.n, "time")}` });
    if (fooled) {
      // Quote their best fib if it was the night's most-picked one.
      const bf = s.best_fib, quote = bf && fooled.who.some((w) => (bf.teams || []).includes(w.name)) ? bf.text : null;
      out.push({ emoji: "⭐", title: "Fib of the Night", who: fooled.who, quote, detail: `Their fibs were picked ${plural(fooled.n, "time")}` });
    }
    return out;
  }
  const whoText = (who) => who.map((w) => `${esc(w.icon)} ${esc(w.name)}`).join(" &amp; ");

  function awardCard(a) {
    return `<div class="award">
      <div class="award-emoji">${a.emoji}</div>
      <div class="award-title">${esc(a.title)}</div>
      <div class="award-who">${whoText(a.who)}</div>
      ${a.quote ? `<div class="award-quote">“${esc(a.quote)}”</div>` : ""}
      <div class="award-detail">${esc(a.detail)}</div>
    </div>`;
  }

  function finale(s, list, o) {
    const ranked = ranks(s.teams);
    // Places 1–3 go on the podium; every team tied for a place stands on that step together.
    const onStep = (place) => ranked.filter((r) => r.rank === place).map((r) => r.t);
    const cols = [[2, "p2", 1.4], [1, "p1", 2.6], [3, "p3", 0.3]].map(([place, cls, d]) => {
      const group = onStep(place);
      if (!group.length) return `<div class="place ${cls} empty"></div>`;
      const who = group.map((t) => `<div class="pod-team ${t.id === o.me ? "me" : ""}">
          <div class="pod-icon">${esc(t.icon)}</div><div class="pod-name">${esc(t.name)}</div></div>`).join("");
      return `<div class="place ${cls} ${group.length > 1 ? "tied" : ""} ${group.length > 3 ? "crowd" : ""}" style="--d:${d}s">
        <div class="pod-who"><div class="pod-teams">${who}</div>
          <div class="pod-score">${plural(group[0].score, "pt")}${group.length > 1 ? " · tie" : ""}</div></div>
        <div class="block">${place}</div>
      </div>`;
    }).join("");
    const rest = ranked.filter((r) => r.rank > 3);
    const mine = o.me ? ranked.find((r) => r.t.id === o.me) : null;
    return `<div class="finale">
      ${mine ? `<div class="my-place">${mine.rank === 1 ? (onStep(1).length > 1 ? "You tied for first! 🎉" : "You won! 🎉") : `You finished #${mine.rank}`}</div>` : ""}
      <div class="podium">${cols}</div>
      ${rest.length ? `<ol class="scores rest">${scoreRows(rest, { me: o.me })}</ol>` : ""}
      ${list.length ? `<div class="recap">${list.map((a) => `<span class="rchip">${a.emoji} ${esc(a.title)} · ${a.who.map((w) => esc(w.icon)).join(" ")}</span>`).join("")}</div>` : ""}
    </div>`;
  }

  // Runs the show inside el. o: { me, host, sound, onFinale }. Returns { skip, stop }.
  function ceremony(s, el, o) {
    o = o || {};
    const snd = o.sound, list = awards(s), timers = [];
    const later = (sec, fn) => timers.push(setTimeout(fn, sec * 1000));
    const stop = () => { timers.forEach(clearTimeout); timers.length = 0; };
    let ended = false;

    el.innerHTML = `<div class="ceremony"><div class="spot"></div>
      ${o.host && list.length ? '<div class="row center cer-controls"><button type="button" class="link" data-act="skip">Skip to podium</button></div>' : ""}</div>`;
    const spot = el.querySelector(".spot");

    function showFinale() {
      if (ended) return;
      ended = true;
      stop();
      const ctl = el.querySelector(".cer-controls");
      if (ctl) ctl.remove();
      spot.innerHTML = finale(s, list, o);
      if (snd) { snd.drumroll(2.5); later(2.6, () => snd.fanfare()); }
      later(2.7, confetti);
      if (o.onFinale) o.onFinale();
    }

    if (!list.length) showFinale();
    else {
      spot.innerHTML = '<div class="cer-title">And the awards go to…</div>';
      if (snd) snd.drumroll(2);
      list.forEach((a, i) => later(2.4 + i * 4.5, () => { spot.innerHTML = awardCard(a); if (snd) snd.ding(); }));
      later(2.4 + list.length * 4.5, showFinale);
    }
    return { skip: showFinale, stop };
  }

  function confetti() {
    if (matchMedia("(prefers-reduced-motion: reduce)").matches) return;
    const box = document.createElement("div");
    box.className = "confetti";
    const colors = ["#ff4f9a", "#ffc83d", "#2fe0bd", "#8f6bff", "#4aa8ff", "#ffffff"];
    for (let i = 0; i < 150; i++) {
      const p = document.createElement("i");
      p.style.left = Math.random() * 100 + "vw";
      p.style.background = colors[i % colors.length];
      p.style.setProperty("--x", (Math.random() * 30 - 15).toFixed(1) + "vw");
      p.style.setProperty("--r", Math.round(Math.random() * 1080 - 540) + "deg");
      p.style.animationDuration = (2.6 + Math.random() * 2.4).toFixed(2) + "s";
      p.style.animationDelay = (Math.random() * 0.8).toFixed(2) + "s";
      box.appendChild(p);
    }
    document.body.appendChild(box);
    setTimeout(() => box.remove(), 6500);
  }

  return {
    sb, $, esc, plural, rpc, store, recall, toast, watch, clock, ICONS,
    questionHead, tiles, revealList, revealTiming, revealPlan, scoreboard, standings, teamBubbles, ceremony, confetti
  };
})();

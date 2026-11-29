// Shared by the team page (index.html) and the host page (host.html).
window.Fibs = (function () {
  "use strict";
  const cfg = window.FAMILY_FIBS_CONFIG || {};
  const sb = window.supabase.createClient(cfg.supabaseUrl, cfg.supabaseAnonKey, { auth: { persistSession: false } });

  const $ = (id) => document.getElementById(id);
  const esc = (v) => String(v == null ? "" : v).replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]));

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

  // Keep a screen in sync with the game. Any screen that changes something
  // "pokes" the room so everyone refreshes at once; polling is the fallback.
  function watch(code, key, onState) {
    let last = null, busy = false, again = false;
    async function refresh() {
      if (busy) { again = true; return; }
      busy = true;
      try {
        const state = await rpc("fib_state", { p_code: code, p_key: key });
        const json = JSON.stringify(state);
        if (json !== last) { last = json; onState(state); }
        $("offline").hidden = true;
      } catch (e) {
        $("offline").hidden = false;
      } finally {
        busy = false;
        if (again) { again = false; refresh(); }
      }
    }
    const channel = sb.channel("fibs-" + code.toUpperCase())
      .on("broadcast", { event: "poke" }, refresh)
      .subscribe();
    setInterval(refresh, 3000);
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

  function questionHead(state) {
    return `<div class="qnum">Question ${state.game.number} of ${state.game.total}</div>
      <h2 class="prompt">${esc(state.question.prompt)}</h2>`;
  }

  // Fakes first, the real answer last, revealed one after another.
  function revealList(state) {
    return '<ol class="reveal">' + state.reveal.map((c, i) => {
      const voters = c.voters.length
        ? c.voters.map((v) => `<span class="chip">${esc(v)}</span>`).join("")
        : '<span class="muted">Nobody fell for it</span>';
      return `<li class="reveal-card ${c.truth ? "truth" : ""}" style="animation-delay:${i * 0.6}s">
        <div class="reveal-text">${esc(c.text)}</div>
        <div class="reveal-by">${c.truth ? "★ The real answer" : "Fake by " + esc(c.author)}</div>
        <div class="reveal-voters">${voters}</div>
      </li>`;
    }).join("") + "</ol>";
  }

  // Scoreboard / who's-done list, depending on the stage.
  function board(state, opts) {
    const o = opts || {};
    const stage = state.game.stage;
    const teams = state.teams;
    const myId = state.me && state.me.id;
    const scoring = stage === "reveal" || stage === "done";
    const doneCount = teams.filter((t) => t.done).length;
    const title = stage === "lobby" ? `Teams (${teams.length})`
      : stage === "write" ? `Answers in: ${doneCount}/${teams.length}`
      : stage === "vote" ? `Votes in: ${doneCount}/${teams.length}`
      : stage === "done" ? "Final scores" : "Scores";
    if (!teams.length) return `<h3>${title}</h3><p class="muted">No teams yet.</p>`;
    let rank = 0, prev = null;
    const rows = teams.map((t, i) => {
      if (t.score !== prev) { rank = i + 1; prev = t.score; }
      const status = stage === "write" || stage === "vote"
        ? `<span class="status ${t.done ? "in" : ""}">${t.done ? "✓" : "…"}</span>` : "";
      const score = stage === "lobby" ? ""
        : `<span class="score">${t.score}${scoring && t.gained ? `<span class="gain">+${t.gained}</span>` : ""}</span>`;
      const remove = o.host ? `<button type="button" class="x" data-remove="${esc(t.id)}" data-name="${esc(t.name)}" title="Remove team">×</button>` : "";
      return `<li class="${t.id === myId ? "me" : ""}">
        ${stage !== "lobby" ? `<span class="rank">${rank}</span>` : ""}
        <span class="name">${esc(t.name)}${t.id === myId ? ' <span class="muted">(you)</span>' : ""}</span>
        ${status}${score}${remove}</li>`;
    }).join("");
    return `<h3>${title}</h3><ul class="teams">${rows}</ul>`;
  }

  function winners(state) {
    const top = state.teams.length ? state.teams[0].score : 0;
    return state.teams.filter((t) => t.score === top).map((t) => t.name);
  }

  return { sb, $, esc, rpc, store, recall, toast, watch, questionHead, revealList, board, winners };
})();

// yarde side panel: talks to the native host (extension/host/yarde_host.py) — no network requests.
// The host pushes a "snapshot" event whenever state, health or memory/CPU changes; nothing is polled here.
const HOST = "com.yarde.host";
const RECONNECT_MS = 3000;
const STATE_LABEL = { running: "실행 중", stopped: "중지됨", absent: "미생성", unknown: "시스템 중지", disabled: "비활성" };

const $ = id => document.getElementById(id);
const el = (tag, cls, text) => { const n = document.createElement(tag); if (cls) n.className = cls; if (text != null) n.textContent = text; return n; };
// A connect hint is opened in a tab only when it points at this machine; anything else is copy-only.
const loopbackUrl = c => {
  try {
    const u = new URL(c.split(" ")[0]);
    return (u.protocol === "http:" || u.protocol === "https:") && (u.hostname === "127.0.0.1" || u.hostname === "[::1]");
  } catch (e) { return false; }
};
const bytes = b => b >= 1073741824 ? (b / 1073741824).toFixed(1) + " GB" : Math.round(b / 1048576) + " MB";

let port = null, nextId = 1, confirmDown = null, toastTimer = null, retryTimer = null;
let last = null;      // snapshot being shown
let stale = true;     // true while `last` came from storage and the host has not answered yet
const pending = new Map();   // request id -> resolve
const working = new Map();   // service name (or "*") -> label shown on its button

function connect() {
  clearTimeout(retryTimer);
  port = chrome.runtime.connectNative(HOST);
  port.onMessage.addListener(msg => {
    if (msg.event === "snapshot") return onSnapshot(msg);
    const done = pending.get(msg.id);
    if (done) { pending.delete(msg.id); done(msg); }
  });
  port.onDisconnect.addListener(() => {
    const err = chrome.runtime.lastError ? chrome.runtime.lastError.message : "";
    port = null;
    pending.forEach(done => done({ ok: false, error: "host 연결 끊김" })); pending.clear();
    working.clear();
    showHostMissing(err);
    retryTimer = setTimeout(connect, RECONNECT_MS);   // the panel stays open, so keep trying
  });
  if (document.visibilityState === "visible") request({ cmd: "watch" });
}

function request(body) {
  return new Promise(resolve => {
    if (!port) return resolve({ ok: false, error: "host 연결 없음" });
    const id = nextId++;
    pending.set(id, resolve);
    port.postMessage({ id, ...body });
  });
}

function onSnapshot(snap) {
  last = snap; stale = false;
  if (snap.ok) chrome.storage.local.set({ snapshot: snap });   // shown first the next time the panel opens
  render();
}

function toast(text, isError) {
  const t = $("toast");
  t.textContent = text; t.hidden = false; t.classList.toggle("err", !!isError);
  clearTimeout(toastTimer);
  toastTimer = setTimeout(() => { t.hidden = true; }, isError ? 8000 : 3000);
}

function showHostMissing(err) {
  stale = true;
  render();
  $("summary").className = "pill bad"; $("summary").textContent = "host 연결 안 됨";
  const n = $("notice"); n.hidden = false; n.replaceChildren();
  n.append("네이티브 호스트에 연결하지 못했습니다. 터미널에서 ", el("code", null, "yarde extension install"),
           " 을 실행하면 3초 안에 다시 연결됩니다.");
  if (err) n.append(el("div", "sub", err));
}

async function act(key, body, label) {
  working.set(key, label); confirmDown = null; render();
  const res = await request(body);
  working.delete(key);
  if (res.ok) toast((res.output || []).slice(-1)[0] || "완료");
  else toast(res.error || "실패", true);
  render();   // the host pushes the new state right after the action
}

function serviceCard(s) {
  const card = el("section", "svc"), row = el("div", "row");
  const running = s.state === "running";
  const checking = running && s.health === "unknown";
  const healthy = s.health === "healthy" || s.health === "-";
  const allOpen = s.ports.every(p => p.open);

  const id = el("div", "id"), name = el("div", "name");
  name.append(el("b", null, s.name));
  const pillCls = !running ? (s.state === "unknown" ? "bad" : "off") : checking ? (allOpen ? "off" : "bad") : healthy && allOpen ? "ok" : "bad";
  const pillText = !running ? (STATE_LABEL[s.state] || s.state)
    : s.health === "UNHEALTHY" ? "UNHEALTHY" : !allOpen ? "포트 닫힘" : checking ? "실행 중 · 확인 중" : "실행 중";
  name.append(el("span", "pill " + pillCls, pillText));
  id.append(name, el("div", "image", s.image));
  row.append(id);

  const meter = el("div", "meter");
  if (running && s.mem != null) {
    const ratio = s.mem_limit ? s.mem / s.mem_limit : 0;
    const nums = el("div", "nums");
    nums.append(el("b", null, bytes(s.mem)), el("span", null, s.mem_limit ? "/ " + bytes(s.mem_limit) : ""));
    meter.append(nums);
    if (s.mem_limit) {
      const track = el("div", "track"), fill = el("div", "fill" + (ratio > 0.9 ? " hot" : ""));
      fill.style.width = Math.min(100, Math.round(ratio * 100)) + "%";
      track.append(fill); meter.append(track);
    }
    meter.title = "메모리 사용량 / 제한";
  } else {
    meter.append(el("div", "sub", running ? "메모리 확인 중" : "—"));
  }
  row.append(meter);

  const cpu = el("div", "cpu");
  if (running && s.cpu != null) { cpu.append(el("b", null, s.cpu.toFixed(1) + "%"), el("span", "sub", "CPU")); cpu.title = "코어 1개 기준 사용률 (직전 측정 이후 평균)"; }
  else cpu.append(el("span", "sub", running ? "CPU …" : "—"));
  row.append(cpu);

  const btn = el("button", "btn");
  const busyLabel = working.get(s.name) || working.get("*") || (s.busy ? "작업 중…" : null);
  if (busyLabel) { btn.textContent = busyLabel; btn.disabled = true; }
  else if (s.state === "unknown" || s.state === "disabled") { btn.textContent = "—"; btn.disabled = true; }
  else if (running) {
    const armed = confirmDown === s.name;
    btn.textContent = armed ? "정말 내리기" : "내리기";
    if (armed) btn.classList.add("confirm");
    btn.addEventListener("click", () => {
      if (confirmDown !== s.name) { confirmDown = s.name; render(); setTimeout(() => { if (confirmDown === s.name) { confirmDown = null; render(); } }, 4000); return; }
      act(s.name, { cmd: "down", service: s.name }, "내리는 중…");
    });
  } else {
    btn.textContent = "올리기"; btn.classList.add("up");
    btn.addEventListener("click", () => act(s.name, { cmd: "up", service: s.name }, "올리는 중…"));
  }
  if (stale) btn.disabled = true;   // never act on a picture the host has not confirmed yet
  row.append(btn);
  card.append(row);

  const detail = el("div", "detail");
  detail.append(el("span", "label", "포트"));
  s.ports.forEach(p => {
    const chip = el("span", "port" + (running ? (p.open ? " open" : " closed") : ""), "127.0.0.1:" + p.host);
    chip.title = running ? (p.open ? "열림 (TCP 연결 확인)" : "닫힘") : "서비스가 실행 중이 아님";
    detail.append(chip);
  });
  if (s.connect.length) {
    detail.append(el("span", "gap"), el("span", "label", "접속"));
    s.connect.forEach(c => {
      const isUrl = loopbackUrl(c);
      const chip = el("button", "chip" + (isUrl ? " link" : ""), c);
      chip.title = isUrl ? "새 탭에서 열기" : "클릭하면 복사";
      chip.addEventListener("click", () => {
        if (isUrl) chrome.tabs.create({ url: c.split(" ")[0] });
        else navigator.clipboard.writeText(c).then(() => toast("복사됨: " + c), () => toast("복사 실패", true));
      });
      detail.append(chip);
    });
  }
  card.append(detail);
  return card;
}

function render() {
  const d = last;
  if (!d) return;
  const sum = $("summary"), notice = $("notice"), upAll = $("upAll"), list = $("list");
  notice.hidden = true; notice.replaceChildren();
  list.classList.toggle("stale", stale);
  if (!d.ok) { sum.className = "pill bad"; sum.textContent = "오류"; notice.hidden = false; notice.textContent = d.error || "상태를 읽지 못했습니다."; return; }
  const svcs = d.services;
  const good = svcs.filter(s => s.state === "running" && (s.health === "healthy" || s.health === "-") && s.ports.every(p => p.open)).length;
  const checking = svcs.some(s => s.state === "running" && s.health === "unknown");
  const down = svcs.filter(s => s.state !== "running").length;
  sum.className = "pill " + (!d.system ? "bad" : checking || stale ? "off" : good === svcs.length ? "ok" : "off");
  sum.textContent = !d.system ? "container system 중지" : checking ? "health 확인 중" : `${good}/${svcs.length} 정상`;
  const at = new Date(d.ts * 1000).toLocaleTimeString("ko-KR", { hour12: false });
  $("checked").textContent = stale ? `${at} 값 · 갱신 중` : `${at} 기준`;
  upAll.hidden = !d.system || down === 0;
  upAll.disabled = stale || working.size > 0;
  if (!d.system) {
    notice.hidden = false;
    notice.append("container system이 꺼져 있어 컨테이너 서비스를 볼 수 없습니다.");
    const b = el("button", "btn", working.has("*") ? "복구 중…" : "복구 (init + up all)");
    b.disabled = stale || working.size > 0;
    b.addEventListener("click", () => act("*", { cmd: "recover" }, "복구 중…"));
    notice.append(el("div"), b);
  }
  list.replaceChildren(...svcs.map(serviceCard));
}

$("upAll").addEventListener("click", () => act("*", { cmd: "up-all" }, "올리는 중…"));
// A side panel stays open for hours: collect only while it is actually visible.
document.addEventListener("visibilitychange", () => {
  if (!port) return;
  request({ cmd: document.visibilityState === "visible" ? "watch" : "pause" });
});

// Show the previous snapshot at once (dimmed), then let the host replace it.
chrome.storage.local.get("snapshot").then(saved => {
  if (!last && saved && saved.snapshot) { last = saved.snapshot; render(); }
}).catch(() => {});
connect();

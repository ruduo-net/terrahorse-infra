"use strict";

const $ = (id) => document.getElementById(id);
const form = $("filters");
const number = new Intl.NumberFormat("en");
const dateFormat = new Intl.DateTimeFormat("en-GB", { day: "numeric", month: "short", timeZone: "UTC" });
const syncFormat = new Intl.DateTimeFormat("en-GB", {
  day: "numeric", month: "short", hour: "2-digit", minute: "2-digit", timeZone: "Europe/Vilnius",
});
const vilniusDate = new Intl.DateTimeFormat("sv-SE", { timeZone: "Europe/Vilnius" });
const first = $("first");
const last = $("last");

function element(tag, text, className) {
  const node = document.createElement(tag);
  if (text !== undefined) node.textContent = text;
  if (className) node.className = className;
  return node;
}

function setPreset(days) {
  last.value = vilniusDate.format(new Date());
  const end = new Date(last.value);
  end.setUTCDate(end.getUTCDate() - days + 1);
  first.value = end.toISOString().slice(0, 10);
  document.querySelectorAll("[data-days]").forEach((button) => {
    button.setAttribute("aria-pressed", String(Number(button.dataset.days) === days));
  });
}

function renderTable(id, section) {
  const container = $(id);
  if (!section.rows.length) {
    container.replaceChildren(element("p", "No matching records in this range.", "empty"));
    return;
  }
  const wrapper = element("div", undefined, "table-wrap");
  const table = element("table");
  const header = table.createTHead().insertRow();
  section.columns.forEach((column, i) => {
    const th = element("th", column, typeof section.rows[0][i] === "number" && column !== "Status" ? "numerical" : "");
    th.scope = "col";
    header.append(th);
  });
  const body = table.createTBody();
  for (const row of section.rows) {
    const tr = body.insertRow();
    row.forEach((value, i) => {
      const td = tr.insertCell();
      if (section.columns[i] === "Status" || section.columns[i] === "Level") {
        td.append(element("span", value, "pill" + (value >= 500 || value === "error" ? " danger" : "")));
      } else {
        td.textContent = value === null ? "—" : typeof value === "number" ? number.format(value) : value;
        if (typeof value === "number") td.className = "numerical";
      }
    });
  }
  wrapper.append(table);
  container.replaceChildren(wrapper);
}

function renderBars(id, rows, maximum, format = (count) => number.format(count)) {
  const target = $(id);
  if (!rows.length) {
    target.replaceChildren(element("p", "No matching records in this range.", "empty"));
    return;
  }
  const list = element("ul", undefined, "bar-list");
  for (const [label, count, share] of rows) {
    const item = element("li");
    const line = element("div", undefined, "bar-label");
    line.append(element("span", label), element("span", format(count, share)));
    const bar = element("progress");
    bar.max = maximum || 1;
    bar.value = count;
    bar.setAttribute("aria-label", label);
    item.append(line, bar);
    list.append(item);
  }
  target.replaceChildren(list);
}

function renderTrend(result) {
  const target = $("trend");
  const details = $("trend-details");
  $("bucket").textContent = { day: "Daily", week: "Weekly", month: "Monthly" }[result.bucket] + " requests";
  details.hidden = result.traffic.length === 0;
  if (details.hidden) {
    target.replaceChildren(element("p", "No cached traffic in this date range.", "empty"));
    return;
  }

  const periods = new Map(result.traffic.map(([day, requests]) => [day, requests]));
  const start = new Date(result.first);
  const end = new Date(result.last);
  if (result.bucket === "month") start.setUTCDate(1);
  if (result.bucket === "week") start.setUTCDate(start.getUTCDate() - (start.getUTCDay() + 6) % 7);
  const days = [];
  const count = result.bucket === "month" ? 1 + (end.getUTCFullYear() - start.getUTCFullYear()) * 12 + end.getUTCMonth() - start.getUTCMonth() : Math.floor((end - start) / 86400000) + 1;
  if (count > 300 && result.bucket === "month") start.setUTCMonth(start.getUTCMonth() + count - 300);
  for (const date = new Date(start); date <= end;) {
    const day = date.toISOString().slice(0, 10);
    days.push([day, periods.get(day) || 0]);
    if (result.bucket === "month") date.setUTCMonth(date.getUTCMonth() + 1);
    else date.setUTCDate(date.getUTCDate() + (result.bucket === "week" ? 7 : 1));
  }

  const maximum = Math.max(1, ...days.map(([, requests]) => requests));
  const wrap = element("div", undefined, "chart-wrap");
  const axis = element("div", undefined, "chart-axis");
  axis.append(element("span", number.format(maximum)), element("span", "0"));
  const grid = element("div", undefined, "chart-grid");
  const chart = element("div", undefined, "chart");
  chart.setAttribute("aria-hidden", "true");
  const labels = new Set([0, Math.floor((days.length - 1) / 2), days.length - 1]);
  days.forEach(([day, requests], i) => {
    const column = element("div", undefined, "chart-column");
    const bar = element("div", undefined, "chart-bar");
    bar.style.setProperty("--height", (100 * requests / maximum) + "%");
    column.title = day + " · " + number.format(requests) + " requests";
    column.append(bar);
    if (labels.has(i)) column.append(element("span", dateFormat.format(new Date(day)), "chart-date"));
    chart.append(column);
  });
  grid.append(chart);
  wrap.append(axis, grid);
  target.replaceChildren(wrap);
  renderTable("trend-table", { columns: ["Period starts", "Requests", "Server errors"], rows: result.traffic });
}

function render(result) {
  const stats = result.summary;
  $("requests").textContent = number.format(stats.requests);
  $("page-views").textContent = number.format(stats.page_views);
  $("server-errors").textContent = number.format(stats.server_errors);
  $("paid").textContent = number.format(stats.paid);
  $("error-rate").textContent = stats.requests
    ? (100 * stats.server_errors / stats.requests).toFixed(2) + "% of inbound requests"
    : "HTTP 5xx responses";
  $("cache-state").textContent = result.last_sync
    ? number.format(result.fetched) + " cached events · last overlapping sync " + syncFormat.format(new Date(result.last_sync))
    : "No CloudWatch sync for these dates · Vilnius time";
  $("report-range").textContent = result.first + " to " + result.last;
  $("checkout-views").textContent = number.format(stats.checkout_views) + " successful checkout page requests";
  renderTrend(result);
  const sections = result.sections;
  renderBars("sources", sections.sources.rows, sections.sources.rows[0]?.[1],
    (count, share) => number.format(count) + " · " + number.format(share) + "%");
  const milestones = sections.milestones.rows[0];
  const stages = milestones ? [[1, "Contact recorded"], [2, "Shipping selected"], [3, "Payment started"],
    [4, "Authorized"], [5, "Paid"], [6, "Failed or cancelled"]].map(([i, label]) => [label, milestones[i]]) : [];
  renderBars("milestones", stages, milestones?.[0]);
  renderBars("delivery", sections.delivery.rows.map(([kind, count]) => [kind === "courier" ? "Courier" : "Parcel locker", count]),
    sections.delivery.rows[0]?.[1]);
  for (const key of ["slow", "http", "operational"]) renderTable(key, sections[key]);
  renderTable("checkout-events", sections.checkout);
}

let busy = false;
form.addEventListener("submit", async (event) => {
  event.preventDefault();
  if (busy) return;
  const syncing = event.submitter?.value === "sync";
  const notice = $("notice");
  notice.classList.remove("error");
  if (first.value > last.value) {
    notice.textContent = "The start date must be on or before the end date.";
    notice.classList.add("error");
    return;
  }
  const params = Object.fromEntries(new FormData(form));
  busy = true;
  form.setAttribute("aria-busy", "true");
  const controls = Array.from(form.elements);
  controls.forEach((control) => { control.disabled = true; });
  notice.textContent = syncing ? "Reading CloudWatch… Complete AWS sign-in in the terminal if prompted." : "Reading the local DuckDB cache…";
  try {
    const response = await fetch(syncing ? "/api/sync" : "/api/report", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify(params),
    });
    const data = await response.json();
    if (!response.ok) throw new Error(data.error);
    render(data);
    notice.textContent = syncing
      ? "Sync complete. " + number.format(data.fetched) + " cached events in this range."
      : data.fetched ? "" : "No cached events in this range. Use Sync from CloudWatch to download logs.";
  } catch (error) {
    notice.classList.add("error");
    notice.textContent = error.message || "The report could not load.";
  } finally {
    busy = false;
    form.removeAttribute("aria-busy");
    controls.forEach((control) => { control.disabled = false; });
  }
});

for (const preset of document.querySelectorAll("[data-days]")) {
  preset.addEventListener("click", () => { setPreset(Number(preset.dataset.days)); form.requestSubmit(); });
}
for (const input of [first, last]) {
  input.addEventListener("change", () => {
    document.querySelectorAll("[data-days]").forEach((button) => button.setAttribute("aria-pressed", "false"));
  });
}
$("environment").addEventListener("change", () => form.requestSubmit());
setPreset(7);
form.requestSubmit();

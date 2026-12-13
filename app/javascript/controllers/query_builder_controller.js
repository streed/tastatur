import { Controller } from "@hotwired/stimulus"

// The chart builder: rows a person clicks together, written out as query text
// into the widget's `query` field on every change.
//
// THE TEXT IS THE ONLY THING SAVED. The rows sit outside the widget's param
// scope (see QueryBuilderLine) and exist to produce text. `lineToQuery` below
// mirrors Analytics::Query::Builder.line_to_query, which is what reopens a saved
// query as rows; change one and change the other, and the Ruby spec pins the
// shapes.
//
// Typing in the text field DETACHES the rows: they stop writing, and say so,
// until the author changes a row again (which means "start over from the
// rows") or picks a template. A builder that silently overwrote hand-written
// text on the next click would lose work; one that never wrote again would be
// a trap. A query the rows cannot represent opens detached for the same
// reason.
export default class extends Controller {
  static targets = ["rows", "line", "template", "query", "add", "status"]
  static values = { detached: Boolean, max: { type: Number, default: 6 } }

  connect() {
    this.counter = this.lineTargets.length
    this.lineTargets.forEach((line) => this.syncVisibility(line))
    this.refreshControls()
    // A widget just switched to "Chart" has no query yet: give it the one the
    // starting row describes, so saving straight away saves a working chart.
    if (!this.detachedValue && this.queryTarget.value.trim() === "") this.write()
    if (this.detachedValue) {
      this.say("This query goes beyond what the rows can show, so the rows are not driving it. Change a row to start over from the rows.")
    }
  }

  // --- Row changes ----------------------------------------------------------

  rebuild(event) {
    const line = event.target.closest("[data-query-builder-target='line']")
    if (line) this.syncVisibility(line)

    this.detachedValue = false
    this.say("")
    this.write()
  }

  add() {
    if (this.lineTargets.length >= this.maxValue) return

    const html = this.templateTarget.innerHTML.replaceAll("NEW_LINE", `${this.counter++}`)
    this.rowsTarget.insertAdjacentHTML("beforeend", html)
    const line = this.lineTargets[this.lineTargets.length - 1]
    this.syncVisibility(line)

    this.detachedValue = false
    this.say("")
    this.write()
    this.refreshControls()
  }

  remove(event) {
    if (this.lineTargets.length <= 1) return

    event.target.closest("[data-query-builder-target='line']").remove()
    this.detachedValue = false
    this.say("")
    this.write()
    this.refreshControls()
  }

  // --- The text -------------------------------------------------------------

  editedByHand() {
    if (this.detachedValue) return

    this.detachedValue = true
    this.say("Edited by hand. Changing a row will rewrite the query from the rows.")
  }

  useTemplate(event) {
    const query = event.target.value
    if (!query) return

    this.queryTarget.value = query
    this.detachedValue = true
    this.say("Started from a ready-made chart. Edit the query below, or change a row to start over from the rows.")
    event.target.value = ""
  }

  write() {
    if (this.detachedValue) return

    this.queryTarget.value = this.lineTargets.map((line) => this.lineToQuery(this.read(line))).join("\n")
  }

  // --- One row --------------------------------------------------------------

  read(line) {
    const field = (name) => line.querySelector(`[name$="[${name}]"]`)?.value?.trim() ?? ""
    return {
      measure: field("measure"),
      event: field("event"),
      funnel: field("funnel"),
      transform: field("transform"),
      filterDimension: field("filter_dimension"),
      filterValue: field("filter_value"),
      label: field("label")
    }
  }

  lineToQuery(line) {
    const quote = (text) => `"${String(text).replaceAll("\\", "\\\\").replaceAll("\"", "\\\"")}"`
    const filter = line.filterDimension && line.filterValue ? [[line.filterDimension, line.filterValue]] : []
    const selector = (pairs) =>
      pairs.length === 0 ? "" : `{${pairs.map(([key, value]) => `${key}=${quote(value)}`).join(", ")}}`

    let base
    switch (line.measure) {
      case "visitors":
      case "sessions":
      case "pageviews":
        base = `${line.measure}${selector(filter)}`
        break
      case "events":
        base = `events${selector([["event", line.event], ...filter])}`
        break
      case "event_rate":
        base = `rate(visitors${selector([["event", line.event], ...filter])}, visitors${selector(filter)})`
        break
      default:
        base = `${line.measure}(${quote(line.funnel)})`
    }

    const rolling = line.transform.match(/^rolling:(\d+)$/)
    let wrapped = base
    if (rolling) wrapped = `rolling(${base}, ${rolling[1]})`
    else if (line.transform === "cumulative") wrapped = `cumulative(${base})`
    else if (line.transform === "previous") wrapped = `previous(${base})`

    return line.label ? `${wrapped} as ${quote(line.label)}` : wrapped
  }

  // Show only the fields the chosen measure uses: an event for the two event
  // measures, a funnel for the funnel ones, and the extra filter for anything
  // but a funnel (a funnel takes the widget's own filters, not a row's).
  syncVisibility(line) {
    const measure = this.read(line).measure
    const needs = {
      event: ["events", "event_rate"].includes(measure),
      funnel: measure.startsWith("funnel"),
      filter: !measure.startsWith("funnel")
    }
    line.querySelectorAll("[data-query-builder-needs]").forEach((element) => {
      element.hidden = !needs[element.dataset.queryBuilderNeeds]
    })
  }

  refreshControls() {
    this.addTarget.hidden = this.lineTargets.length >= this.maxValue
  }

  say(message) {
    this.statusTarget.textContent = message
    this.statusTarget.hidden = message === ""
  }
}

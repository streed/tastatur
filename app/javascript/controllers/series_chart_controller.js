import { Controller } from "@hotwired/stimulus"

// Crosshair and tooltip for a query chart (QueryChartHelper).
//
// chart_controller.js does the same for the fixed visitors/pageviews chart and
// knows its two series by name; this one reads the series list from the
// tooltip's data and the already-formatted values from each band, so it holds
// no knowledge of what is plotted. Without JavaScript the chart, its legend and
// its data table are all still there.
export default class extends Controller {
  static targets = ["band", "tooltip"]

  connect() {
    this.labels = JSON.parse(this.tooltipTarget.dataset.labels || "[]")
    this.series = JSON.parse(this.tooltipTarget.dataset.series || "[]")
    this.bandTargets.forEach((band) => {
      band.addEventListener("mouseenter", this.show)
      band.addEventListener("mousemove", this.move)
      band.addEventListener("mouseleave", this.hide)
    })
  }

  disconnect() {
    this.bandTargets.forEach((band) => {
      band.removeEventListener("mouseenter", this.show)
      band.removeEventListener("mousemove", this.move)
      band.removeEventListener("mouseleave", this.hide)
    })
  }

  show = (event) => {
    const { index } = event.currentTarget.dataset
    const values = JSON.parse(event.currentTarget.dataset.values || "[]")

    // Built with DOM nodes, not innerHTML: a series label is text the
    // dashboard's author typed.
    const tip = this.tooltipTarget
    tip.replaceChildren()

    const heading = document.createElement("p")
    heading.className = "label mb-1.5"
    heading.textContent = this.labels[index] ?? ""
    tip.append(heading)

    this.series.forEach((series, i) => {
      const row = document.createElement("p")
      row.className = "flex items-center gap-2 num"

      const swatch = document.createElement("span")
      swatch.className = "inline-block w-2.5 h-0.5"
      swatch.style.background = series.color

      const value = document.createElement("span")
      value.className = "font-semibold"
      value.textContent = values[i] ?? "–"

      const name = document.createElement("span")
      name.className = "text-muted"
      name.textContent = series.label

      row.append(swatch, value, name)
      tip.append(row)
    })

    tip.classList.remove("hidden")
    event.currentTarget.setAttribute("fill", "rgba(22,21,15,0.035)")
  }

  move = (event) => {
    const box = this.element.getBoundingClientRect()
    const tip = this.tooltipTarget

    // Flip to the left of the cursor near the right edge so the tooltip never
    // pushes the page into a horizontal scroll.
    let left = event.clientX - box.left + 14
    if (left + tip.offsetWidth > box.width) left = event.clientX - box.left - tip.offsetWidth - 14

    tip.style.left = `${Math.max(0, left)}px`
    tip.style.top = `${Math.max(0, event.clientY - box.top - tip.offsetHeight - 12)}px`
  }

  hide = (event) => {
    this.tooltipTarget.classList.add("hidden")
    event.currentTarget.setAttribute("fill", "transparent")
  }
}

// LiveView can replace both rows and columns, for example after "Show outcomes".
function labelCells(table) {
  const labels = Array.from(table.tHead.rows[0].cells, header => {
    const label = header.querySelector("a") || header
    const short = header.querySelector("[data-column-label]")
    if (short) return short.dataset.columnLabel
    return label.textContent.trim().replace(/\s+/g, " ")
  })

  for (const body of table.tBodies) {
    for (const row of body.rows) {
      for (const cell of row.cells) {
        if (cell.cellIndex && cell.colSpan === 1) {
          cell.dataset.mobileLabel = labels[cell.cellIndex]
        }
      }
    }
  }
  table.setAttribute("data-mobile-table", "")
}

// Use the original links so LiveView handles the URL, filters and page reset.
function updateTable(table) {
  labelCells(table)
  const links = Array.from(table.tHead.querySelectorAll('a[id^="sort-"]'))
  table.querySelector("caption.mobile-sort")?.remove()
  if (!links.length) return

  const caption = table.createCaption()
  caption.className = "mobile-sort"

  const field = document.createElement("select")
  field.id = table.id + "-sort-field"
  const label = document.createElement("label")
  label.htmlFor = field.id
  label.textContent = "Sort by"
  caption.append(label, field)

  const active = links.find(link => link.classList.contains("text-foreground"))
  if (!active) {
    const placeholder = new Option("Choose a column", "")
    placeholder.disabled = true
    field.add(placeholder)
  }
  for (const link of links) {
    field.add(new Option(link.textContent.trim(), link.id))
  }
  field.value = active?.id || ""
  field.onchange = () => links.find(link => link.id === field.value).click()

  if (active) {
    const ascending = active.querySelector(".hero-chevron-up-micro")
    const direction = document.createElement("button")
    direction.id = table.id + "-sort-direction"
    direction.type = "button"
    direction.textContent = ascending ? "Ascending" : "Descending"
    direction.setAttribute("aria-label", ascending
      ? "Ascending. Switch to descending"
      : "Descending. Switch to ascending")
    direction.onclick = () => active.click()
    caption.append(direction)
  }
}

export default {
  mounted() { updateTable(this.el) },
  beforeUpdate() {
    this.focused = this.el.querySelector(".mobile-sort :focus")?.id
  },
  updated() {
    updateTable(this.el)
    if (this.focused) document.getElementById(this.focused)?.focus({preventScroll: true})
  },
}

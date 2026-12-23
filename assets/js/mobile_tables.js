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

export default {
  mounted() { labelCells(this.el) },
  updated() { labelCells(this.el) },
}

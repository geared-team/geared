---
name: geared-ui
description: Design or review Geared LiveView dashboards, charts, filters and tables. Use this skill for the analytics app. The marketing site has separate styles.
---

# Geared dashboards

Start with the question that the page answers. Show the value and its unit first. Keep coverage, stale data, and estimates visible. Put the calculation in the existing disclosure. Use the section links for detailed charts.

Use the shared components in `lib/geared_web/components`. Keep the palette in `assets/css/app.css`. Use `metric-summary` with the metric key in `data-metric`. Use purple for spend, cyan for deliveries, pink for human hours, and blue for agent time. Keep the plot colors available for agents and teams. Label each series.

Use `Charts.switch`, `Charts.axes`, and `Charts.plot` for charts with two axes. State both units and the time interval. Supply the table from the same data. Check keyboard navigation, touch, expansion, and Escape. Check the last tick and forecast label at narrow widths.

Use `GearedWeb.Table.header` for sortable columns. Keep the numeric headers and values aligned. Show missing values separately from zero. Preserve the date range and applicable filters through links and browser history.

Compare the summary, table, and destination with the same filters. Explain any difference in scope near the link. Check both themes at phone and desktop widths.

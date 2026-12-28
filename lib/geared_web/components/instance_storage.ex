defmodule GearedWeb.InstanceStorage do
  use GearedWeb, :html

  attr :report, :map, required: true

  def storage(assigns) do
    ~H"""
    <.card id="system-storage" title="PostgreSQL storage">
      <p class="text-sm text-muted-foreground">
        Tables and indexes in the current schema use <strong class="text-foreground">{size_label(@report.total_bytes)}</strong>.
      </p>
      <dl class="my-3 divide-y divide-border text-sm">
        <div :for={{name, bytes} <- @report.groups} class="flex justify-between gap-2 py-2">
          <dt>{name}</dt>
          <dd class="font-medium tabular-nums">{size_label(bytes)}</dd>
        </div>
      </dl>
      <div class="space-y-3 text-sm text-muted-foreground">
        <p :if={@report.growth} id="storage-growth">
          The average daily change since {DateTime.to_date(@report.growth.since)} UTC is {size_label(
            @report.growth.daily_bytes
          )}.
          <%= if @report.growth.projected_bytes do %>
            At this rate, tables will use {size_label(@report.growth.projected_bytes)} in 30 days.
          <% else %>
            Geared does not forecast continued decreases in storage.
          <% end %>
        </p>
        <p :if={!@report.growth}>
          Growth and the 30-day forecast need a daily snapshot from at least 24 hours ago.
        </p>
        <p id="storage-retention">
          <%= if @report.retention.days do %>
            The retention limit is {@report.retention.days} days.
          <% else %>
            Geared keeps all raw data. This estimate uses a 32-day limit.
          <% end %>
          <%= if @report.retention.bytes do %>
            Rows that meet the age limit for deletion account for about {size_label(
              @report.retention.bytes
            )}.
          <% else %>
            The sample has too few rows for an estimate.
          <% end %>
          The estimate assumes equal space per row in each table. It uses a sample for large tables. It excludes payloads, commits and pull request events.
          PostgreSQL can reuse space without returning it to the disk.
        </p>
      </div>
    </.card>
    """
  end
end

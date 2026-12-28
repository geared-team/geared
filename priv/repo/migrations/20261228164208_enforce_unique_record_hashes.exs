defmodule Geared.Repo.Migrations.EnforceUniqueRecordHashes do
  use Ecto.Migration
  import Ecto.Query

  def up do
    # Keep older servers from inserting duplicates during the index rebuild.
    schema = String.replace(prefix() || "public", ~s("), ~s(""))

    execute ~s(LOCK TABLE "#{schema}".events, "#{schema}".metric_points IN SHARE ROW EXCLUSIVE MODE)

    flush()

    for name <- [:events, :metric_points] do
      source = Atom.to_string(name)

      # Preserve historical rows and their rollups. Only the first copy needs the replay key.
      copies =
        from(r in source,
          where: not is_nil(r.record_hash),
          select: %{
            id: r.id,
            number: over(row_number(), partition_by: r.record_hash, order_by: r.id)
          }
        )

      from(r in source, join: c in subquery(copies), on: r.id == c.id, where: c.number > 1)
      |> repo().update_all([set: [record_hash: nil]], prefix: prefix(), timeout: :infinity)

      create unique_index(name, [:record_hash],
               name: "#{name}_unique_record_hash",
               where: "record_hash IS NOT NULL"
             )

      # PostgreSQL assigns a different name when Cloud copies a table with LIKE.
      drop_if_exists index(name, [:record_hash])
      drop_if_exists index(name, [:record_hash], name: "#{name}_record_hash_idx")
    end
  end

  def down do
    for name <- [:events, :metric_points] do
      create index(name, [:record_hash], where: "record_hash IS NOT NULL")
      drop index(name, [:record_hash], name: "#{name}_unique_record_hash")
    end
  end
end

defmodule GearedCloud.PoolBusyError do
  defexception message: "All organization pools are busy. Try again shortly.", plug_status: 503
end

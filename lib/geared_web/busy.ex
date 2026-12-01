defimpl Plug.Exception, for: DBConnection.ConnectionError do
  # The pool had no free connection in time, or the database is down: the
  # busy page of `GearedWeb.ErrorHTML` with status 503.
  def status(_exception), do: 503
  def actions(_exception), do: []
end

defmodule Effectorio.Web.Endpoint do
  use Phoenix.Endpoint, otp_app: :effectorio

  @session_options [
    store: :cookie,
    key: "_effectorio",
    signing_salt: "operator-session",
    same_site: "Strict"
  ]
  socket("/live", Phoenix.LiveView.Socket, websocket: [connect_info: [session: @session_options]])

  plug(:local_host)

  plug(Plug.Static,
    at: "/dashboard",
    from: {:effectorio, "priv/static/dashboard"},
    only: ~w(app.css app.js)
  )

  plug(Plug.Static, at: "/vendor/phoenix", from: :phoenix, only: ~w(phoenix.min.js))

  plug(Plug.Static,
    at: "/vendor/live-view",
    from: :phoenix_live_view,
    only: ~w(phoenix_live_view.min.js)
  )

  plug(Plug.RequestId)
  plug(Plug.Session, @session_options)
  plug(Effectorio.Web.Router)

  # Only localhost and hosts the operator names with --web-host may open the dashboard.
  defp local_host(%Plug.Conn{host: host} = conn, _) do
    if host in config(:hosts, ["127.0.0.1", "localhost"]),
      do: conn,
      else: conn |> send_resp(400, "Open the dashboard from localhost.") |> halt()
  end
end

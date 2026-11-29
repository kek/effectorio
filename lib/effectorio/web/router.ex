defmodule Effectorio.Web.Router do
  use Phoenix.Router
  import Phoenix.LiveView.Router

  pipeline :browser do
    plug(:accepts, ["html"])
    plug(:fetch_session)
    plug(:protect_from_forgery)

    plug(:put_secure_browser_headers, %{
      "content-security-policy" => "default-src 'self'; frame-ancestors 'none'"
    })

    plug(:put_root_layout, html: {Effectorio.Web.Layout, :root})
  end

  scope "/", Effectorio.Web do
    pipe_through(:browser)
    live("/", FactoryLive)
  end
end

import Config

config :phoenix, :json_library, JSON

config :effectorio, Effectorio.Web.Endpoint,
  adapter: Bandit.PhoenixAdapter,
  url: [host: "127.0.0.1"],
  pubsub_server: Effectorio.Web.PubSub,
  live_view: [signing_salt: "factory-console"],
  render_errors: [formats: [html: Effectorio.Web.ErrorHTML], layout: false],
  check_origin: ["//127.0.0.1", "//localhost"]

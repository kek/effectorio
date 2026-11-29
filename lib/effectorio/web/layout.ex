defmodule Effectorio.Web.Layout do
  use Phoenix.Component

  def root(assigns) do
    ~H"""
    <!DOCTYPE html>
    <html lang="en">
      <head>
        <meta charset="utf-8" />
        <meta name="viewport" content="width=device-width, initial-scale=1" />
        <meta name="csrf-token" content={Plug.CSRFProtection.get_csrf_token()} />
        <title>Factory controller · Effectorio</title>
        <link rel="stylesheet" href="/dashboard/app.css" />
        <script defer src="/vendor/phoenix/phoenix.min.js"></script>
        <script defer src="/vendor/live-view/phoenix_live_view.min.js"></script>
        <script defer src="/dashboard/app.js"></script>
      </head>
      <body>{@inner_content}</body>
    </html>
    """
  end
end

defmodule Effectorio.Web.ErrorHTML do
  def render(template, _assigns), do: Phoenix.Controller.status_message_from_template(template)
end

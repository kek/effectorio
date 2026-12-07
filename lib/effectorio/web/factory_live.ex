defmodule Effectorio.Web.FactoryLive do
  use Phoenix.LiveView

  alias Effectorio.{Bot, Pi.Controller}
  alias Effectorio.Web.{Factory, Overview, Trace}

  @inactive [:stopped, :complete, :blocked]

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket) do
      Factory.subscribe()
      Overview.subscribe()
    end

    socket =
      assign(socket,
        run: 0,
        view: nil,
        objective: nil,
        form: Factory.last_launch(),
        default_objective: Controller.default_objective(),
        form_error: nil,
        filter: :all,
        selection: :latest,
        selected: nil,
        detail: nil,
        tab: :result,
        trace: :unavailable,
        tools: [],
        overview: Overview.snapshot(),
        window: "10m"
      )

    {:ok, refresh(socket)}
  end

  @impl true
  def handle_info(:factory_updated, socket), do: {:noreply, refresh(socket)}

  def handle_info(:overview_updated, socket),
    do: {:noreply, assign(socket, :overview, Overview.snapshot())}

  @impl true
  def handle_event("edit", %{"run" => form}, socket),
    do: {:noreply, assign(socket, form: form, form_error: nil)}

  def handle_event("start", %{"run" => form}, socket) do
    Factory.remember_launch(form)
    objective = form |> Map.get("objective", "") |> String.trim()
    objective = if objective == "", do: Controller.default_objective(), else: objective
    bot = Map.get(form, "bot", Bot.operator_default())

    result =
      case Integer.parse(Map.get(form, "rounds", "0")) do
        {rounds, ""} when rounds >= 0 -> Factory.start(objective, rounds, bot)
        _ -> {:error, :invalid_rounds}
      end

    socket = assign(socket, :form, form)

    case result do
      :ok -> {:noreply, socket |> assign(:form_error, nil) |> refresh()}
      {:error, reason} -> {:noreply, assign(socket, :form_error, start_error(reason))}
    end
  end

  def handle_event("control", %{"action" => action}, socket)
      when action in ["pause", "resume", "stop"] do
    result = Factory.control(socket.assigns.run, String.to_existing_atom(action))

    socket =
      case result do
        :ok ->
          assign(socket, :form_error, nil)

        _ ->
          assign(socket, :form_error, "The controller state changed. Check its current status.")
      end

    {:noreply, refresh(socket)}
  end

  def handle_event("filter", %{"kind" => kind}, socket) when kind in ["all", "errors"] do
    filter = if kind == "errors", do: :errors, else: :all
    {:noreply, socket |> assign(filter: filter, selection: :latest) |> select()}
  end

  def handle_event("inspect", %{"sequence" => sequence}, socket) do
    case Integer.parse(sequence) do
      {number, ""} ->
        {:noreply, socket |> assign(selection: number, tab: :result) |> select()}

      _ ->
        {:noreply, socket}
    end
  end

  def handle_event("window", %{"window" => window}, socket) do
    if window in Overview.windows(),
      do: {:noreply, assign(socket, :window, window)},
      else: {:noreply, socket}
  end

  def handle_event("tab", %{"name" => tab}, socket) when tab in ["result", "program", "trace"] do
    {:noreply, socket |> assign(:tab, String.to_existing_atom(tab)) |> select()}
  end

  defp refresh(socket) do
    snapshot = Factory.snapshot()

    socket =
      if snapshot.run != socket.assigns.run do
        assign(socket,
          selection: :latest,
          filter: :all,
          tab: :result,
          form_error: nil,
          form: Factory.last_launch()
        )
      else
        socket
      end

    socket |> assign(snapshot) |> select()
  end

  defp select(socket) do
    tools = if socket.assigns.view, do: socket.assigns.view.tools, else: []
    tools = if socket.assigns.filter == :errors, do: Enum.reject(tools, & &1.success), else: tools
    selected = Enum.find(tools, &(&1.sequence == socket.assigns.selection)) || List.first(tools)
    socket = assign(socket, :tools, tools)
    previous = socket.assigns.selected

    if selected do
      cached? = previous == selected && socket.assigns.detail != nil

      detail =
        if cached? do
          socket.assigns.detail
        else
          case Factory.result(socket.assigns.run, selected.sequence) do
            {:ok, detail} -> detail
            _ -> nil
          end
        end

      trace =
        cond do
          socket.assigns.tab != :trace -> :unavailable
          cached? && match?({:ok, _, _}, socket.assigns.trace) -> socket.assigns.trace
          true -> Trace.preview(selected.artifact_dir)
        end

      assign(socket, selected: selected, detail: detail, trace: trace)
    else
      assign(socket, selected: nil, detail: nil, trace: :unavailable)
    end
  end

  defp active?(view), do: view != nil and view.state not in @inactive

  defp status(nil), do: "Idle"
  defp status(%{state: :paused}), do: "Paused"
  defp status(%{state: :complete}), do: "Complete"
  defp status(%{state: :blocked}), do: "Blocked"
  defp status(%{state: :stopped}), do: "Stopped"
  defp status(%{intent: :stop}), do: "Stopping"
  defp status(%{intent: :pause}), do: "Pausing"
  defp status(%{state: :starting}), do: "Starting"
  defp status(_), do: "Running"

  defp tone(%{state: :blocked}), do: "error"
  defp tone(%{state: state}) when state in [:running, :starting, :complete], do: "good"
  defp tone(_), do: "neutral"

  defp start_error(:invalid_rounds), do: "Enter zero or a positive whole number of rounds."

  defp start_error(:invalid_bot),
    do:
      "Enter a bot ID of up to 32 lowercase letters, digits, underscores, or hyphens, starting with a letter."

  defp start_error(:already_running), do: "A controller is already running for this dashboard."
  defp start_error(reason), do: "The controller could not start (#{inspect(reason)})."

  defp reason(:operator_needed), do: "Pi needs operator input."
  defp reason(:bot_in_use), do: "Another local gameplay session already controls this bot."
  defp reason(:no_eyg_activity), do: "Pi stopped without recording an EYG completion."
  defp reason(:pi_prompt_failed), do: "The Pi prompt failed or was interrupted."

  defp reason(:pi_context_recovery_required),
    do:
      "Pi reached its context limit with an uncertain EYG outcome. Inspect the receipts and live state before continuing."

  defp reason(:pi_context_exhausted),
    do: "Pi reached its context limit again after starting a fresh session for this round."

  defp reason(:pi_startup_timeout), do: "Pi did not respond during startup."
  defp reason(:controller_exit), do: "The controller process exited."
  defp reason({:pi_exit, code}), do: "Pi exited with status #{code}."
  defp reason({:pi_rpc, command, detail}), do: "Pi rejected #{command}. #{detail}"
  defp reason(other), do: inspect(other)

  defp metric(nil, _key, default), do: default
  defp metric(view, key, _default), do: Map.fetch!(view, key)
  defp utc(time), do: Calendar.strftime(time, "%H:%M:%S")
  defp duration(nil), do: "—"
  defp duration(ms) when ms < 1_000, do: "#{ms} ms"
  defp duration(ms), do: "#{Float.round(ms / 1_000, 1)} s"
  defp purpose(tool), do: tool.purpose || "EYG program"

  defp production(overview, window), do: Map.get(overview.production, window)

  defp per_minute(count, ticks) when ticks > 0, do: count * 3600 / ticks
  defp per_minute(_, _), do: 0

  defp rate(value) when value == 0, do: "0"
  defp rate(value) when abs(value) < 10, do: :erlang.float_to_binary(value / 1, decimals: 1)
  defp rate(value), do: value |> round() |> Integer.to_string()

  defp net(item, ticks) do
    value = per_minute(item["produced"] - item["consumed"], ticks)
    if value > 0, do: "+" <> rate(value), else: rate(value)
  end

  defp net_tone(%{"produced" => p, "consumed" => c}) when p > c, do: "good-text"
  defp net_tone(%{"produced" => p, "consumed" => c}) when p < c, do: "error-text"
  defp net_tone(_), do: "quiet"

  defp item_label(name), do: name |> String.replace("-", " ") |> String.capitalize()

  @map_legend [
    {"m", "Machines", "#8ee3c1"},
    {"d", "Drills", "#c79a62"},
    {"p", "Power", "#ff9f43"},
    {"b", "Belts", "#e8d36a"},
    {"i", "Inserters", "#7fb3ff"},
    {"c", "Chests", "#a8806a"},
    {"f", "Pipes", "#6fb7ad"},
    {"t", "Defense", "#e58bd6"},
    {"o", "Other", "#64727f"},
    {"r", "Ore", "#3c4a40"},
    {"w", "Water", "#244f75"},
    {"e", "Enemies", "#ff5c5c"},
    {"@", "Bot", "#ffffff"}
  ]
  @map_colors Map.new(@map_legend, fn {symbol, _, color} -> {symbol, color} end)
  defp map_legend, do: @map_legend

  defp map_box(rows) do
    width = rows |> Enum.map(&String.length/1) |> Enum.max(fn -> 1 end)
    "0 0 #{width} #{max(length(rows), 1)}"
  end

  # One rectangle per horizontal run of equal cells keeps the SVG small.
  defp map_runs(rows) do
    for {row, y} <- Enum.with_index(rows),
        {symbol, x, length} <- runs(row),
        color = Map.get(@map_colors, symbol),
        color != nil,
        do: %{x: x, y: y, width: length, color: color}
  end

  defp runs(row) do
    row
    |> String.graphemes()
    |> Enum.chunk_by(& &1)
    |> Enum.map_reduce(0, fn [symbol | _] = run, x ->
      {{symbol, x, length(run)}, x + length(run)}
    end)
    |> elem(0)
  end

  @impl true
  def render(assigns) do
    ~H"""
    <header class="topbar">
      <div class="shell topbar-inner">
        <a class="brand" href="/" aria-label="Effectorio dashboard">
          <span class="brand-mark" aria-hidden="true"><i></i><i></i><i></i></span>
          Effectorio
        </a>
        <span class="engine">Pi <span>·</span> EYG</span>
      </div>
    </header>

    <main class="shell">
      <div class="page-heading">
        <h1>Factory controller</h1>
        <span class={["badge", tone(@view)]} id="controller-state" role="status">
          <i aria-hidden="true"></i>{status(@view)}
        </span>
        <span :if={@view} class="badge neutral" id="assigned-bot">Bot {@view.bot}</span>
      </div>

      <section class="panel launch-panel" aria-label="Controller controls">
        <%= if active?(@view) do %>
          <div class="run-controls">
            <div>
              <h2>Current objective</h2>
              <p class="objective">{@objective}</p>
            </div>
            <div class="control-buttons">
              <button :if={@view.state == :paused} class="primary" phx-click="control" phx-value-action="resume">
                Resume
              </button>
              <button :if={@view.state != :paused} phx-click="control" phx-value-action="pause" disabled={@view.intent != :run}>
                Pause
              </button>
              <button class="stop" phx-click="control" phx-value-action="stop" disabled={@view.intent == :stop}>
                Stop
              </button>
            </div>
          </div>
          <p :if={@view.intent in [:pause, :stop] and @view.state != :paused} class="hint">
            Waiting for the current Pi prompt to settle.
          </p>
        <% else %>
          <form id="start-controller" phx-change="edit" phx-submit="start">
            <div class="launch-fields">
              <label class="form-objective">
                <span>Objective</span>
                <textarea name="run[objective]" rows="2" placeholder={@default_objective} aria-describedby="objective-help">{@form["objective"]}</textarea>
              </label>
              <label class="rounds-field">
                <span>Rounds</span>
                <input type="number" min="0" step="1" name="run[rounds]" value={@form["rounds"]} required />
              </label>
              <label class="bot-field">
                <span>Bot ID</span>
                <input type="text" name="run[bot]" value={@form["bot"]} pattern="[a-z](?:[a-z0-9_]|-){0,31}" maxlength="32" required />
              </label>
              <button class="primary" type="submit" phx-disable-with="Starting…">Start controller</button>
            </div>
            <p id="objective-help" class="hint">Leave the objective blank for factory expansion and defense. Use 0 rounds to keep going.</p>
          </form>
        <% end %>

        <p :if={@form_error} class="notice error-text" role="alert">{@form_error}</p>
        <p :if={@view && @view.reason} class="notice error-text" role="alert">{reason(@view.reason)}</p>
      </section>

      <dl class="metrics">
        <div class="metric"><dt>Current round</dt><dd>{metric(@view, :round, 0)}</dd></div>
        <div class="metric"><dt>Rounds complete</dt><dd>{metric(@view, :completed_rounds, 0)}</dd></div>
        <div class="metric"><dt>EYG calls</dt><dd>{metric(@view, :tool_count, 0)}</dd></div>
        <div class="metric"><dt>EYG errors</dt><dd class={metric(@view, :failed_tools, 0) > 0 && "error-text"}>{metric(@view, :failed_tools, 0)}</dd></div>
      </dl>

      <div class="overview">
        <section class="panel production" aria-labelledby="production-title">
          <div class="panel-header">
            <h2 id="production-title">Production</h2>
            <div class="segmented" aria-label="Statistics window">
              <button :for={window <- Overview.windows()} type="button" phx-click="window" phx-value-window={window}
                aria-pressed={to_string(@window == window)}>{window}</button>
            </div>
          </div>
          <p :if={@overview.error} class="notice error-text" role="alert">{@overview.error}</p>
          <%= case production(@overview, @window) do %>
            <% nil -> %>
              <p class="empty">Waiting for the first statistics poll.</p>
            <% %{"items" => []} -> %>
              <p class="empty">Nothing was produced or consumed in the last {@window}.</p>
            <% stats -> %>
              <div class="production-table">
                <div class="production-row production-head" aria-hidden="true">
                  <span>Item</span><span>Made/min</span><span>Used/min</span><span>Net/min</span>
                </div>
                <div :for={item <- stats["items"]} class="production-row">
                  <span class="item-name">{item_label(item["name"])}</span>
                  <span>{rate(per_minute(item["produced"], stats["ticks"]))}</span>
                  <span>{rate(per_minute(item["consumed"], stats["ticks"]))}</span>
                  <span class={net_tone(item)}>{net(item, stats["ticks"])}</span>
                </div>
              </div>
              <p :if={stats["truncated"]} class="hint pad">Showing the 64 busiest items.</p>
          <% end %>
          <p :if={@overview.updated_at} class="hint pad">Updated {utc(@overview.updated_at)} UTC · refreshes every 15 s</p>
        </section>

        <section class="panel minimap" aria-labelledby="map-title">
          <div class="panel-header">
            <h2 id="map-title">Base map</h2>
            <span :if={@overview.map} class="quiet mono">
              {@overview.map["cell"]} tiles/cell · around the bot
            </span>
          </div>
          <%= if @overview.map do %>
            <svg class="map" viewBox={map_box(@overview.map["rows"])}
              shape-rendering="crispEdges" role="img" aria-label="Schematic map of the base around the bot">
              <rect width="100%" height="100%" fill="#11171d" />
              <rect :for={run <- map_runs(@overview.map["rows"])} x={run.x} y={run.y} width={run.width} height="1" fill={run.color} />
            </svg>
            <ul class="legend">
              <li :for={{_, label, color} <- map_legend()}><i style={"background: #{color}"}></i>{label}</li>
            </ul>
          <% else %>
            <p class="empty">Waiting for the first map poll.</p>
          <% end %>
        </section>
      </div>

      <div class="workspace">
        <div class="activity-column">
          <section class="panel activity" aria-labelledby="activity-title">
            <div class="panel-header">
              <h2 id="activity-title">EYG activity</h2>
              <div class="segmented" aria-label="Filter activity">
                <button type="button" phx-click="filter" phx-value-kind="all" aria-pressed={to_string(@filter == :all)}>All</button>
                <button type="button" phx-click="filter" phx-value-kind="errors" aria-pressed={to_string(@filter == :errors)}>Errors</button>
              </div>
            </div>
            <div :if={@view && @view.current_tool} class="running-tool" role="status">
              <span class="pulse"></span>
              <span>{purpose(@view.current_tool)}</span>
              <span class="quiet">Running</span>
            </div>
            <p :if={@tools == []} class="empty">
              {if @filter == :errors, do: "No EYG errors yet.", else: "No completed EYG calls yet."}
            </p>
            <div :if={@tools != []} class="activity-table">
              <div class="table-header" aria-hidden="true"><span>Call</span><span>Finished (UTC)</span><span>Outcome</span></div>
              <button
                :for={tool <- @tools}
                id={"call-#{tool.sequence}"}
                type="button"
                class={["tool-row", @selected && @selected.sequence == tool.sequence && "selected"]}
                aria-pressed={to_string(@selected && @selected.sequence == tool.sequence)}
                phx-click="inspect"
                phx-value-sequence={tool.sequence}
              >
                <span class="tool-name">{purpose(tool)}<small>Round {tool.round} · {duration(tool.duration_ms)}</small></span>
                <time datetime={DateTime.to_iso8601(tool.finished_at)}>{utc(tool.finished_at)}</time>
                <span class={["outcome", if(tool.success, do: "good-text", else: "error-text")]}>
                  {if tool.success, do: "Complete", else: "Error"}
                </span>
              </button>
            </div>
          </section>

          <section class="panel report" aria-labelledby="report-title">
            <div class="panel-header">
              <h2 id="report-title">Latest agent report</h2>
              <span :if={@view && @view.prompt_count > 0} class="quiet">Prompt {@view.prompt_count}</span>
            </div>
            <p :if={@view && @view.last_report} class="report-text">{@view.last_report}</p>
            <p :if={!@view || !@view.last_report} class="empty">Pi has yet to report on this run.</p>
          </section>
        </div>

        <section class="panel inspector" aria-labelledby="inspector-title">
          <div class="panel-header">
            <h2 id="inspector-title">Call inspector</h2>
            <span :if={@selected} class="quiet mono">#{@selected.sequence}</span>
          </div>
          <div :if={!@selected} class="inspector-empty">
            <p>Select a completed call to inspect its result, program, or trace.</p>
          </div>
          <div :if={@selected} class="inspector-body">
            <h3>{purpose(@selected)}</h3>
            <p :if={@selected.error} class="notice error-text">{@selected.error}</p>
            <p :if={@selected.recovery_required} class="notice warning-text">Recovery required. Inspect world state and receipts before retrying.</p>
            <div class="segments tabs" aria-label="Call details">
              <button :for={{id, label} <- [result: "Result", program: "Program", trace: "Trace"]} type="button"
                phx-click="tab" phx-value-name={id} aria-pressed={to_string(@tab == id)}>{label}</button>
            </div>
            <%= case @tab do %>
              <% :result -> %>
                <pre :if={@detail && @detail.value != nil}><code>{format_json(@detail.value)}</code></pre>
                <p :if={!@detail || @detail.value == nil} class="empty">This call returned no value.</p>
              <% :program -> %>
                <pre :if={@detail && @detail.program}><code>{@detail.program}</code></pre>
                <p :if={!@detail || !@detail.program} class="empty">No program was captured for this call.</p>
              <% :trace -> %>
                <%= case @trace do %>
                  <% {:ok, trace, truncated?} -> %>
                    <p :if={truncated?} class="hint">Showing the first 128 KiB of the trace.</p>
                    <pre><code>{trace}</code></pre>
                  <% :unavailable -> %>
                    <p class="empty">No trace preview is available for this call.</p>
                <% end %>
            <% end %>
            <div :if={@selected.artifact_dir} class="artifact">
              <span>Artifact directory</span><code>{@selected.artifact_dir}</code>
            </div>
          </div>
        </section>
      </div>
    </main>
    """
  end

  defp format_json(value) do
    value
    |> :json.format(fn
      nil, _, _ -> "null"
      term, formatter, options -> :json.format_value(term, formatter, options)
    end)
    |> IO.iodata_to_binary()
  end
end

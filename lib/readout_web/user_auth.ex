defmodule ReadoutWeb.UserAuth do
  use ReadoutWeb, :verified_routes
  use Gettext, backend: ReadoutWeb.Gettext

  import Plug.Conn
  import Phoenix.Controller

  alias Readout.{Accounts, Policy}
  alias Readout.Accounts.Scope

  # Make the remember me cookie valid for 14 days. This should match
  # the session validity setting in UserToken.
  @max_cookie_age_in_days 14
  @remember_me_cookie "_readout_web_user_remember_me"
  @remember_me_options [
    sign: true,
    max_age: @max_cookie_age_in_days * 24 * 60 * 60,
    same_site: "Lax"
  ]

  # How old the session token should be before a new one is issued. When a request is made
  # with a session token older than this value, then a new session token will be created
  # and the session and remember-me cookies (if set) will be updated with the new token.
  # Lowering this value will result in more tokens being created by active users. Increasing
  # it will result in less time before a session token expires for a user to get issued a new
  # token. This can be set to a value greater than `@max_cookie_age_in_days` to disable
  # the reissuing of tokens completely.
  @session_reissue_age_in_days 7

  @doc """
  Logs the user in.

  Redirects to the session's `:user_return_to` path
  or falls back to the `signed_in_path/1`.
  """
  def log_in_user(conn, user, params \\ %{}) do
    user_return_to = get_session(conn, :user_return_to)

    scope = Scope.for_user(user)
    Accounts.remember_workspace(scope)

    conn
    |> create_or_extend_session(scope, params)
    |> assign(:current_scope, scope)
    |> delete_session(:user_return_to)
    |> redirect(
      to: if(scope.workspace, do: user_return_to || path_for(scope), else: path_for(scope))
    )
  end

  @doc """
  Logs the user out.

  It clears all session data for safety. See renew_session.
  """
  def log_out_user(conn) do
    user_token = get_session(conn, :user_token)
    user_token && Accounts.delete_user_session_token(user_token)

    if live_socket_id = get_session(conn, :live_socket_id) do
      ReadoutWeb.Endpoint.broadcast(live_socket_id, "disconnect", %{})
    end

    conn
    |> renew_session(nil)
    |> delete_resp_cookie(@remember_me_cookie, @remember_me_options)
    |> redirect(to: ~p"/users/log-in")
  end

  @doc """
  Authenticates the user by looking into the session and remember me token.

  Will reissue the session token if it is older than the configured age.
  """
  def fetch_current_scope_for_user(conn, _opts) do
    with {token, conn} <- ensure_user_token(conn),
         {user, token_inserted_at} <- Accounts.get_user_by_session_token(token) do
      scope = Scope.for_user(user, user.session_workspace_id || get_session(conn, :workspace_id))

      conn
      |> assign(:current_scope, scope)
      |> put_session(:workspace_id, Scope.workspace_id(scope))
      |> maybe_reissue_user_session_token(scope, token_inserted_at)
    else
      nil -> assign(conn, :current_scope, Scope.for_user(nil))
    end
  end

  defp ensure_user_token(conn) do
    if token = get_session(conn, :user_token) do
      {token, conn}
    else
      conn = fetch_cookies(conn, signed: [@remember_me_cookie])

      if token = conn.cookies[@remember_me_cookie] do
        {token, conn |> put_token_in_session(token) |> put_session(:user_remember_me, true)}
      else
        nil
      end
    end
  end

  # Reissue the session token if it is older than the configured reissue age.
  defp maybe_reissue_user_session_token(conn, scope, token_inserted_at) do
    token_age = DateTime.diff(DateTime.utc_now(:second), token_inserted_at, :day)

    if token_age >= @session_reissue_age_in_days do
      create_or_extend_session(conn, scope, %{})
    else
      conn
    end
  end

  # This function is the one responsible for creating session tokens
  # and storing them safely in the session and cookies. It may be called
  # either when logging in, during sudo mode, or to renew a session which
  # will soon expire.
  #
  # When the session is created, rather than extended, the renew_session
  # function will clear the session to avoid fixation attacks. See the
  # renew_session function to customize this behaviour.
  defp create_or_extend_session(conn, %Scope{user: user} = scope, params) do
    token = Accounts.generate_user_session_token(user, Scope.workspace_id(scope))
    remember_me = get_session(conn, :user_remember_me)

    conn
    |> renew_session(user)
    |> put_token_in_session(token)
    |> put_session(:workspace_id, Scope.workspace_id(scope))
    |> maybe_write_remember_me_cookie(token, params, remember_me)
  end

  # Do not renew session if the user is already logged in
  # to prevent CSRF errors or data being lost in tabs that are still open
  defp renew_session(conn, user) when conn.assigns.current_scope.user.id == user.id do
    conn
  end

  # This function renews the session ID and erases the whole
  # session to avoid fixation attacks. If there is any data
  # in the session you may want to preserve after log in/log out,
  # you must explicitly fetch the session data before clearing
  # and then immediately set it after clearing, for example:
  #
  #     defp renew_session(conn, _user) do
  #       delete_csrf_token()
  #       preferred_locale = get_session(conn, :preferred_locale)
  #
  #       conn
  #       |> configure_session(renew: true)
  #       |> clear_session()
  #       |> put_session(:preferred_locale, preferred_locale)
  #     end
  #
  defp renew_session(conn, _user) do
    delete_csrf_token()

    conn
    |> configure_session(renew: true)
    |> clear_session()
  end

  defp maybe_write_remember_me_cookie(conn, token, %{"remember_me" => "true"}, _),
    do: write_remember_me_cookie(conn, token)

  defp maybe_write_remember_me_cookie(conn, token, _params, true),
    do: write_remember_me_cookie(conn, token)

  defp maybe_write_remember_me_cookie(conn, _token, _params, _), do: conn

  defp write_remember_me_cookie(conn, token) do
    conn
    |> put_session(:user_remember_me, true)
    |> put_resp_cookie(@remember_me_cookie, token, @remember_me_options)
  end

  defp put_token_in_session(conn, token) do
    conn
    |> put_session(:user_token, token)
    |> put_session(:live_socket_id, user_session_topic(token))
  end

  @doc """
  Disconnects existing sockets for the given tokens.
  """
  def disconnect_sessions(tokens) do
    Enum.each(tokens, fn %{token: token} ->
      ReadoutWeb.Endpoint.broadcast(user_session_topic(token), "disconnect", %{})
    end)
  end

  def subscribe_workspace_switch(token) when is_binary(token) do
    Phoenix.PubSub.subscribe(Readout.PubSub, workspace_topic(token))
  end

  def notify_workspace_switch(token, workspace_id) do
    Phoenix.PubSub.broadcast(
      Readout.PubSub,
      workspace_topic(token),
      {:workspace_switched, workspace_id}
    )
  end

  defp workspace_topic(token), do: user_session_topic(token) <> ":workspace"

  defp user_session_topic(token), do: "users_sessions:#{Base.url_encode64(token)}"

  @doc """
  Handles mounting and authenticating the current_scope in LiveViews.

  ## `on_mount` arguments

    * `:mount_current_scope` - Assigns current_scope
      to socket assigns based on user_token, or nil if
      there's no user_token or no matching user.

    * `:require_authenticated` - Authenticates the user from the session,
      and assigns the current_scope to socket assigns based
      on user_token.
      Redirects to login page if there's no logged user.

  ## Examples

  Use the `on_mount` lifecycle macro in LiveViews to mount or authenticate
  the `current_scope`:

      defmodule ReadoutWeb.PageLive do
        use ReadoutWeb, :live_view

        on_mount {ReadoutWeb.UserAuth, :mount_current_scope}
        ...
      end

  Or use the `live_session` of your router to invoke the on_mount callback:

      live_session :authenticated, on_mount: [{ReadoutWeb.UserAuth, :require_authenticated}] do
        live "/profile", ProfileLive, :index
      end
  """
  def on_mount(:mount_current_scope, _params, session, socket) do
    {:cont, mount_current_scope(socket, session)}
  end

  def on_mount(:require_authenticated, _params, session, socket) do
    socket = mount_current_scope(socket, session)

    if socket.assigns.current_scope && socket.assigns.current_scope.user do
      {:cont, track_activity(socket)}
    else
      socket =
        socket
        |> Phoenix.LiveView.put_flash(:error, gettext("You must log in to access this page."))
        |> Phoenix.LiveView.redirect(to: ~p"/users/log-in")

      {:halt, socket}
    end
  end

  def on_mount(:require_workspace, _params, _session, socket) do
    scope = socket.assigns.current_scope

    cond do
      scope.workspace ->
        {:cont, socket}

      socket.view == ReadoutWeb.NoWorkspaceLive ->
        {:cont, socket}

      socket.view in [ReadoutWeb.SettingsLive.System, ReadoutWeb.SettingsLive.Audit] and
          Policy.can?(scope, :manage_workspaces, :system) ->
        {:cont, socket}

      true ->
        {:halt, Phoenix.LiveView.redirect(socket, to: path_for(scope))}
    end
  end

  def on_mount(:require_sudo_mode, _params, session, socket) do
    socket = mount_current_scope(socket, session)

    if Accounts.sudo_mode?(socket.assigns.current_scope.user, -10) do
      {:cont, socket}
    else
      socket =
        socket
        |> Phoenix.LiveView.put_flash(
          :error,
          gettext("Please sign in again to change your email or password.")
        )
        |> Phoenix.LiveView.redirect(to: ~p"/users/log-in")

      {:halt, socket}
    end
  end

  # Gate a LiveView on a workspace-level policy action, e.g.
  # `on_mount {ReadoutWeb.UserAuth, {:can, :view_audit_log}}`.
  def on_mount({:can, action}, params, session, socket) do
    on_mount({:can, action, :workspace}, params, session, socket)
  end

  def on_mount({:can, action, resource}, _params, session, socket) do
    socket = mount_current_scope(socket, session)

    if allowed_on_mount?(socket.assigns.current_scope, action, resource) do
      {:cont, socket}
    else
      socket =
        socket
        |> Phoenix.LiveView.put_flash(:error, gettext("You don't have access to that page."))
        |> Phoenix.LiveView.redirect(to: signed_in_path(socket))

      {:halt, socket}
    end
  end

  defp allowed_on_mount?(scope, :view_audit_log, :workspace) do
    Policy.can?(scope, :view_all_audit_log, :system) or
      Policy.can?(scope, :view_audit_log, :workspace)
  end

  defp allowed_on_mount?(scope, action, resource), do: Policy.can?(scope, action, resource)

  # "Last active" in the members table: recorded on connected mounts, throttled.
  defp track_activity(socket) do
    if Phoenix.LiveView.connected?(socket) do
      scope = socket.assigns.current_scope
      user = Accounts.touch_last_active(scope.user)
      Phoenix.Component.assign(socket, :current_scope, %{scope | user: user})
    else
      socket
    end
  end

  defp mount_current_scope(socket, session) do
    Phoenix.Component.assign_new(socket, :current_scope, fn ->
      {user, _} =
        if user_token = session["user_token"] do
          Accounts.get_user_by_session_token(user_token)
        end || {nil, nil}

      preferred = (user && user.session_workspace_id) || session["workspace_id"]
      Scope.for_user(user, preferred)
    end)
  end

  @doc "Returns the path to redirect to after log in."
  def signed_in_path(%{assigns: assigns}), do: path_for(assigns[:current_scope])

  defp path_for(%Scope{workspace: nil} = scope) do
    if Policy.can?(scope, :manage_workspaces, :system),
      do: ~p"/settings/workspace/system",
      else: ~p"/workspaces/unassigned"
  end

  defp path_for(_scope), do: ~p"/documents"

  @doc """
  Plug for routes that require the user to be authenticated.
  """
  def require_authenticated_user(conn, _opts) do
    if conn.assigns.current_scope && conn.assigns.current_scope.user do
      conn
    else
      conn
      |> put_flash(:error, gettext("You must log in to access this page."))
      |> maybe_store_return_to()
      |> redirect(to: ~p"/users/log-in")
      |> halt()
    end
  end

  @doc "Guards the dashboard, which has information about the entire instance."
  def require_system_dashboard(conn, _opts) do
    if Policy.can?(conn.assigns.current_scope, :view_system_dashboard, :system) do
      conn
    else
      conn |> send_resp(404, "Not found") |> halt()
    end
  end

  defp maybe_store_return_to(%{method: "GET"} = conn) do
    put_session(conn, :user_return_to, current_path(conn))
  end

  defp maybe_store_return_to(conn), do: conn
end

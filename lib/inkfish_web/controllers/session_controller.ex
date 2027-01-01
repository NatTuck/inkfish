defmodule InkfishWeb.SessionController do
  use InkfishWeb, :controller

  require Logger

  alias Inkfish.Users

  def create(conn, %{"email" => email, "password" => pass}) do
    user = Users.get_user_by_email_and_password(email, pass)

    if user do
      # If this is an admin, hand their password to the secret store for the
      # moment we have it so it can unlock (or bootstrap) the master key and
      # wrap it for them. Failure must never block the login, so catch
      # anything the hook raises.
      if user.is_admin do
        try do
          Inkfish.Secrets.on_admin_login(user, pass)
        rescue
          error ->
            Logger.warning(
              "secret store login hook failed: #{Exception.message(error)}"
            )

            :error
        catch
          kind, reason ->
            Logger.warning(
              "secret store login hook failed: #{inspect(kind)} #{inspect(reason)}"
            )

            :error
        end
      end

      conn
      |> put_session(:user_id, user.id)
      |> put_flash(:info, "Logged in as #{user.email}")
      |> redirect(to: ~p"/dashboard")
    else
      conn
      |> put_flash(:error, "Login failed.")
      |> redirect(to: ~p"/")
    end
  end

  def delete(conn, _params) do
    conn
    |> delete_session(:user_id)
    |> put_flash(:info, "Logged out.")
    |> redirect(to: ~p"/")
  end

  def resume(conn, _params) do
    user = Users.get_user!(get_session(conn, :real_uid))

    conn
    |> delete_session(:real_uid)
    |> put_session(:user_id, user.id)
    |> put_flash(:info, "No longer impersonating anyone.")
    |> redirect(to: ~p"/")
  end
end

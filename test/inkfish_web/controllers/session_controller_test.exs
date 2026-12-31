defmodule InkfishWeb.SessionControllerTest do
  use InkfishWeb.ConnCase
  import Inkfish.Factory

  alias Inkfish.Secrets

  setup do
    state = Inkfish.SecretsHelpers.setup_dir("secrets-session")

    on_exit(fn ->
      Inkfish.SecretsHelpers.cleanup(state)
    end)

    %{dir: elem(state, 0)}
  end

  defp admin_user(password \\ "adminpassword123") do
    insert(:user,
      email: "admin@example.com",
      is_admin: true,
      password: password,
      password_confirmation: password,
      hashed_password: Argon2.hash_pwd_salt(password)
    )
  end

  test "log in", %{conn: conn} do
    form_data = %{
      "email" => "alice@example.com",
      "password" => "alicealice"
    }

    conn = post(conn, ~p"/session", form_data)

    assert Phoenix.Flash.get(conn.assigns[:flash], :info) ==
             "Logged in as alice@example.com"

    assert redirected_to(conn, 302) == ~p"/dashboard"
  end

  test "log out", %{conn: conn} do
    conn =
      conn
      |> login("alice@example.com")
      |> delete(~p"/session")

    assert Phoenix.Flash.get(conn.assigns[:flash], :info) == "Logged out."
    assert get_session(conn, :user_id) == nil
  end

  test "admin login bootstraps the secret store", %{conn: conn} do
    _admin = admin_user()
    assert Secrets.locked?()

    conn =
      post(conn, ~p"/session", %{
        "email" => "admin@example.com",
        "password" => "adminpassword123"
      })

    assert redirected_to(conn, 302) == ~p"/dashboard"
    assert Secrets.status() == :unlocked
  end

  test "failed login does not unlock the secret store", %{conn: conn} do
    _admin = admin_user()

    conn =
      post(conn, ~p"/session", %{
        "email" => "admin@example.com",
        "password" => "wrong-password-123"
      })

    assert redirected_to(conn, 302) == ~p"/"
    assert Secrets.locked?()
  end

  test "a raising secret store hook is logged and does not block login", %{
    conn: conn
  } do
    import Mimic
    import ExUnit.CaptureLog

    Mimic.copy(Inkfish.Secrets)
    _admin = admin_user()

    stub(Inkfish.Secrets, :on_admin_login, fn _user, _pass ->
      raise "boom in hook"
    end)

    log =
      capture_log(fn ->
        conn =
          post(conn, ~p"/session", %{
            "email" => "admin@example.com",
            "password" => "adminpassword123"
          })

        assert redirected_to(conn, 302) == ~p"/dashboard"
        assert get_session(conn, :user_id) != nil
      end)

    assert log =~ "secret store login hook failed"
    assert log =~ "boom in hook"
  end

  test "a throwing secret store hook is logged and does not block login", %{
    conn: conn
  } do
    import Mimic
    import ExUnit.CaptureLog

    Mimic.copy(Inkfish.Secrets)
    _admin = admin_user()

    stub(Inkfish.Secrets, :on_admin_login, fn _user, _pass ->
      throw(:nope)
    end)

    log =
      capture_log(fn ->
        conn =
          post(conn, ~p"/session", %{
            "email" => "admin@example.com",
            "password" => "adminpassword123"
          })

        assert redirected_to(conn, 302) == ~p"/dashboard"
        assert get_session(conn, :user_id) != nil
      end)

    assert log =~ "secret store login hook failed"
    assert log =~ ":nope"
  end
end

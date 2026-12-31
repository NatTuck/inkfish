defmodule InkfishWeb.Admin.SecretControllerTest do
  use InkfishWeb.ConnCase
  import Inkfish.Factory

  alias Inkfish.Secrets

  setup do
    state = Inkfish.SecretsHelpers.setup_dir("secrets-ctrl")

    on_exit(fn ->
      # on_exit runs outside the SQL sandbox, so only clean up in-memory and
      # filesystem state here; the DB rows roll back with the test.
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

  test "secrets page requires admin", %{conn: conn} do
    _admin = admin_user()
    user = insert(:user, email: "notadmin@example.com")

    conn =
      conn
      |> login(user)
      |> get(~p"/admin/secrets")

    assert redirected_to(conn) == ~p"/"
  end

  test "index renders locked state", %{conn: conn} do
    _admin = admin_user()

    conn =
      conn
      |> login("admin@example.com")
      |> get(~p"/admin/secrets")

    html = html_response(conn, 200)
    assert html =~ "Admin Secrets"
    assert html =~ "Locked"
    assert html =~ "Unlock"
  end

  test "unlock with the admin password bootstraps and unlocks", %{conn: conn} do
    _admin = admin_user()
    assert Secrets.locked?()

    conn =
      conn
      |> login("admin@example.com")
      |> post(~p"/admin/secrets/unlock", %{"password" => "adminpassword123"})

    assert redirected_to(conn) == ~p"/admin/secrets"
    assert Secrets.status() == :unlocked
  end

  test "unlock with the wrong password fails and stays locked", %{conn: conn} do
    _admin = admin_user()

    conn =
      conn
      |> login("admin@example.com")
      |> post(~p"/admin/secrets/unlock", %{"password" => "wrongpassword"})

    assert redirected_to(conn) == ~p"/admin/secrets"
    assert Secrets.locked?()
  end

  test "setting a secret while unlocked stores it and never echoes the value",
       %{
         conn: conn
       } do
    _admin = admin_user()

    conn =
      conn
      |> login("admin@example.com")
      |> post(~p"/admin/secrets/unlock", %{"password" => "adminpassword123"})

    assert Secrets.status() == :unlocked

    conn =
      post(conn, ~p"/admin/secrets/put", %{
        "secret" => %{
          "name" => "canvas_api_key",
          "value" => "super-secret-value"
        }
      })

    assert redirected_to(conn) == ~p"/admin/secrets"
    assert {:ok, "super-secret-value"} = Secrets.get("canvas_api_key")

    conn = get(conn, ~p"/admin/secrets")
    html = html_response(conn, 200)
    assert html =~ "canvas_api_key"
    refute html =~ "super-secret-value"
  end

  test "setting a secret while locked is refused", %{conn: conn} do
    _admin = admin_user()

    conn =
      conn
      |> login("admin@example.com")
      |> post(~p"/admin/secrets/put", %{
        "secret" => %{"name" => "canvas_api_key", "value" => "nope"}
      })

    assert redirected_to(conn) == ~p"/admin/secrets"
    assert Secrets.locked?()
    assert {:error, :locked} = Secrets.get("canvas_api_key")
  end

  test "invalid secret names are rejected", %{conn: conn} do
    _admin = admin_user()

    conn =
      conn
      |> login("admin@example.com")
      |> post(~p"/admin/secrets/unlock", %{"password" => "adminpassword123"})

    conn =
      post(conn, ~p"/admin/secrets/put", %{
        "secret" => %{"name" => "Bad Name!", "value" => "x"}
      })

    assert redirected_to(conn) == ~p"/admin/secrets"
    assert {:ok, []} = Secrets.list()
  end

  test "rotate requires the current password and replaces wraps", %{conn: conn} do
    _admin = admin_user()

    conn =
      conn
      |> login("admin@example.com")
      |> post(~p"/admin/secrets/unlock", %{"password" => "adminpassword123"})

    conn =
      conn
      |> post(~p"/admin/secrets/put", %{
        "secret" => %{"name" => "canvas_api_key", "value" => "abc"}
      })

    conn =
      post(conn, ~p"/admin/secrets/rotate", %{"password" => "adminpassword123"})

    assert redirected_to(conn) == ~p"/admin/secrets"
    assert {:ok, "abc"} = Secrets.get("canvas_api_key")

    # Wrong password does not rotate.
    conn =
      post(conn, ~p"/admin/secrets/rotate", %{"password" => "wrong-password"})

    assert redirected_to(conn) == ~p"/admin/secrets"
  end

  test "a wrap that decrypts but does not match the store gets a distinct flash",
       %{conn: conn} do
    _admin = admin_user()

    conn =
      conn
      |> login("admin@example.com")
      |> post(~p"/admin/secrets/unlock", %{"password" => "adminpassword123"})

    admin = Inkfish.Users.get_user_by_email!("admin@example.com")
    wrap = Secrets.get_wrap(admin.id)
    other_key = Inkfish.Secrets.Crypto.random_key()
    salt = Inkfish.Secrets.Crypto.random_salt()
    params = Inkfish.Secrets.Crypto.argon2_params()
    kek = Inkfish.Secrets.Crypto.derive_kek("adminpassword123", salt, params)

    wrapped =
      Inkfish.Secrets.Crypto.encrypt(
        kek,
        other_key,
        Inkfish.Secrets.Crypto.wrap_aad(admin.id)
      )

    wrap
    |> Inkfish.Secrets.SecretKeyWrap.changeset(%{
      salt: salt,
      nonce: wrapped.nonce,
      ciphertext: wrapped.ciphertext,
      tag: wrapped.tag,
      t_cost: params.t_cost,
      m_cost: params.m_cost,
      parallelism: params.parallelism
    })
    |> Inkfish.Repo.update!()

    :ok = Inkfish.Secrets.Server.lock()

    conn =
      post(conn, ~p"/admin/secrets/unlock", %{"password" => "adminpassword123"})

    assert redirected_to(conn) == ~p"/admin/secrets"

    assert Phoenix.Flash.get(conn.assigns[:flash], :error) =~
             "does not match the current secret store"
  end

  test "a stale wrap gets the stale-wrap flash and is dropped", %{conn: conn} do
    _admin = admin_user()

    _admin2 =
      insert(:user,
        email: "admin2@example.com",
        is_admin: true,
        password: "admin2password123",
        password_confirmation: "admin2password123",
        hashed_password: Argon2.hash_pwd_salt("admin2password123")
      )

    # Unlock as admin, then wrap admin2 for a different key. admin2's wrap is
    # now stale but it is not the last wrap (admin's wrap still matches), so
    # unlocking as admin2 takes the :stale_wrap path rather than :wrong_key.
    _conn =
      conn
      |> login("admin@example.com")
      |> post(~p"/admin/secrets/unlock", %{"password" => "adminpassword123"})

    admin2 = Inkfish.Users.get_user_by_email!("admin2@example.com")
    other_key = Inkfish.Secrets.Crypto.random_key()
    salt = Inkfish.Secrets.Crypto.random_salt()
    params = Inkfish.Secrets.Crypto.argon2_params()
    kek = Inkfish.Secrets.Crypto.derive_kek("admin2password123", salt, params)

    wrapped =
      Inkfish.Secrets.Crypto.encrypt(
        kek,
        other_key,
        Inkfish.Secrets.Crypto.wrap_aad(admin2.id)
      )

    admin2.id
    |> Inkfish.Secrets.SecretKeyWrap.owned_changeset(%{
      salt: salt,
      nonce: wrapped.nonce,
      ciphertext: wrapped.ciphertext,
      tag: wrapped.tag,
      t_cost: params.t_cost,
      m_cost: params.m_cost,
      parallelism: params.parallelism
    })
    |> Inkfish.Repo.insert!()

    # Lock, then unlock as admin2 with the wrong wrap.
    :ok = Inkfish.Secrets.Server.lock()

    conn2 =
      build_conn()
      |> login("admin2@example.com")
      |> post(~p"/admin/secrets/unlock", %{"password" => "admin2password123"})

    assert redirected_to(conn2) == ~p"/admin/secrets"

    assert Phoenix.Flash.get(conn2.assigns[:flash], :error) =~
             "your key wrap is stale"

    assert Secrets.get_wrap(admin2.id) == nil

    assert Secrets.get_wrap(
             Inkfish.Users.get_user_by_email!("admin@example.com").id
           ) != nil
  end
end

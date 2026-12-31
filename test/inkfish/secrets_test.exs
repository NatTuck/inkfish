defmodule Inkfish.SecretsTest do
  use Inkfish.DataCase, async: false
  import Inkfish.Factory

  alias Inkfish.Secrets

  setup do
    state = Inkfish.SecretsHelpers.setup_dir("secrets-test")

    on_exit(fn ->
      # on_exit runs outside the SQL sandbox, so only clean up in-memory and
      # filesystem state here; the DB rows roll back with the test.
      Inkfish.SecretsHelpers.cleanup(state)
    end)

    %{dir: elem(state, 0)}
  end

  defp admin_fixture(password \\ "adminpassword123") do
    user =
      insert(:user,
        is_admin: true,
        password: password,
        password_confirmation: password,
        hashed_password: Argon2.hash_pwd_salt(password)
      )

    {user, password}
  end

  test "a fresh store is locked and has no secrets" do
    assert Secrets.locked?()
    assert Secrets.status() == :locked
    assert {:ok, []} = Secrets.list()
    assert {:error, :locked} = Secrets.get("canvas_api_key")
    assert {:error, :locked} = Secrets.put("canvas_api_key", "abc")
  end

  test "first admin login bootstraps the store and wraps the key" do
    {admin, password} = admin_fixture()

    assert {:ok, :bootstrapped} = Secrets.on_admin_login(admin, password)
    assert Secrets.status() == :unlocked
    assert Secrets.get_wrap(admin.id) != nil
  end

  test "secrets can be stored and read once unlocked" do
    {admin, password} = admin_fixture()
    {:ok, :bootstrapped} = Secrets.on_admin_login(admin, password)

    assert :ok = Secrets.put("canvas_api_key", "tok-123")
    assert {:ok, "tok-123"} = Secrets.get("canvas_api_key")
    assert {:ok, [%{name: "canvas_api_key"}]} = Secrets.list()
  end

  test "the secret value is never written to disk in plaintext" do
    {admin, password} = admin_fixture()
    {:ok, :bootstrapped} = Secrets.on_admin_login(admin, password)
    :ok = Secrets.put("canvas_api_key", "super-secret-token-value")

    on_disk = File.read!(Inkfish.Secrets.Store.file_path())
    refute on_disk =~ "super-secret-token-value"
  end

  test "a second admin with no wrap stays locked until the store is unlocked" do
    {admin1, pass1} = admin_fixture()
    {admin2, pass2} = admin_fixture()

    # Admin 1 initializes the store.
    {:ok, :bootstrapped} = Secrets.on_admin_login(admin1, pass1)
    # Simulate a restart: forget the key in memory.
    :ok = Inkfish.Secrets.Server.lock()
    assert Secrets.locked?()

    # Admin 2 has no wrap, so their login cannot unlock the store.
    assert {:ok, :locked_no_wrap} = Secrets.on_admin_login(admin2, pass2)
    assert Secrets.locked?()

    # Admin 1 can unlock with their password.
    assert {:ok, :unlocked} = Secrets.on_admin_login(admin1, pass1)
    assert Secrets.status() == :unlocked
  end

  test "an admin who logs in while unlocked gets wrapped" do
    {admin1, pass1} = admin_fixture()
    {admin2, pass2} = admin_fixture()

    {:ok, :bootstrapped} = Secrets.on_admin_login(admin1, pass1)
    assert Secrets.get_wrap(admin2.id) == nil

    assert {:ok, :wrapped} = Secrets.on_admin_login(admin2, pass2)
    assert Secrets.get_wrap(admin2.id) != nil
  end

  test "unwrapping with the wrong password fails and leaves the store locked" do
    {admin, _password} = admin_fixture()
    {:ok, :bootstrapped} = Secrets.on_admin_login(admin, "adminpassword123")
    :ok = Inkfish.Secrets.Server.lock()

    assert {:error, :unwrap_failed} =
             Secrets.on_admin_login(admin, "wrong-password-123")

    assert Secrets.locked?()
  end

  test "non-admin login does nothing" do
    user = insert(:user)
    assert {:ok, :not_admin} = Secrets.on_admin_login(user, "whatever")
    assert Secrets.locked?()
  end

  test "rotate re-encrypts secrets and invalidates other wraps" do
    {admin1, pass1} = admin_fixture()
    {admin2, pass2} = admin_fixture()

    {:ok, :bootstrapped} = Secrets.on_admin_login(admin1, pass1)
    {:ok, :wrapped} = Secrets.on_admin_login(admin2, pass2)
    :ok = Secrets.put("canvas_api_key", "token-before-rotation")

    assert {:ok, :rotated} = Secrets.rotate(admin1, pass1)

    # The acting admin still has a wrap and the secret still decrypts.
    assert Secrets.get_wrap(admin1.id) != nil
    assert Secrets.get_wrap(admin2.id) == nil
    assert {:ok, "token-before-rotation"} = Secrets.get("canvas_api_key")

    # Admin 2 can no longer unlock after a restart; admin 1 can.
    :ok = Inkfish.Secrets.Server.lock()
    assert {:ok, :locked_no_wrap} = Secrets.on_admin_login(admin2, pass2)
    assert Secrets.locked?()
    assert {:ok, :unlocked} = Secrets.on_admin_login(admin1, pass1)
    assert {:ok, "token-before-rotation"} = Secrets.get("canvas_api_key")
  end

  test "a stale wrap is dropped when it no longer matches the store" do
    {admin1, pass1} = admin_fixture()
    {admin2, pass2} = admin_fixture()
    {:ok, :bootstrapped} = Secrets.on_admin_login(admin1, pass1)
    {:ok, :wrapped} = Secrets.on_admin_login(admin2, pass2)

    # Rewrite admin 2's wrap so it unwraps a different key than the store's.
    other_key = Inkfish.Secrets.Crypto.random_key()
    wrap = Secrets.get_wrap(admin2.id)
    salt = Inkfish.Secrets.Crypto.random_salt()
    params = Inkfish.Secrets.Crypto.argon2_params()
    kek = Inkfish.Secrets.Crypto.derive_kek(pass2, salt, params)

    wrapped =
      Inkfish.Secrets.Crypto.encrypt(
        kek,
        other_key,
        Inkfish.Secrets.Crypto.wrap_aad(admin2.id)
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

    assert {:ok, :stale_wrap} = Secrets.on_admin_login(admin2, pass2)
    assert Secrets.locked?()
    assert Secrets.get_wrap(admin2.id) == nil
  end

  test "re-initializing does not overwrite an existing store" do
    {admin, pass} = admin_fixture()
    {:ok, :bootstrapped} = Secrets.on_admin_login(admin, pass)
    :ok = Secrets.put("canvas_api_key", "keep-me")

    assert {:ok, :wrapped} = Secrets.on_admin_login(admin, pass)
    assert {:ok, "keep-me"} = Secrets.get("canvas_api_key")
  end

  test "rotate requires an unlocked store" do
    {admin, pass} = admin_fixture()
    assert {:error, :locked} = Secrets.rotate(admin, pass)
  end

  test "password change rewraps the key while unlocked" do
    {admin, old_pass} = admin_fixture("oldpassword1234")
    {:ok, :bootstrapped} = Secrets.on_admin_login(admin, old_pass)

    assert {:ok, :rewrapped} =
             Secrets.on_password_changed(admin, "newpassword1234")

    :ok = Inkfish.Secrets.Server.lock()
    assert {:ok, :unlocked} = Secrets.on_admin_login(admin, "newpassword1234")
    assert Secrets.status() == :unlocked
  end

  test "last wrap cannot be removed" do
    {admin, pass} = admin_fixture()
    {:ok, :bootstrapped} = Secrets.on_admin_login(admin, pass)

    assert Secrets.last_wrap_for?(admin.id)
    assert {:error, :last_wrap} = Secrets.remove_wrap(admin)
    assert Secrets.get_wrap(admin.id) != nil
  end

  test "a wrap can be removed when another admin still has one" do
    {admin1, pass1} = admin_fixture()
    {admin2, pass2} = admin_fixture()
    {:ok, :bootstrapped} = Secrets.on_admin_login(admin1, pass1)
    {:ok, :wrapped} = Secrets.on_admin_login(admin2, pass2)

    refute Secrets.last_wrap_for?(admin2.id)
    assert :ok = Secrets.remove_wrap(admin2)
    assert Secrets.get_wrap(admin2.id) == nil
    assert Secrets.last_wrap_for?(admin1.id)
  end

  test "demoting the last wrapped admin is refused" do
    {admin1, pass1} = admin_fixture()
    editor = insert(:user, is_admin: true)
    {:ok, :bootstrapped} = Secrets.on_admin_login(admin1, pass1)

    assert {:error, changeset} =
             Inkfish.Users.admin_update_user(
               admin1,
               %{"is_admin" => false},
               editor
             )

    assert "cannot demote the last admin with a wrapped secret key" in Enum.map(
             changeset.errors,
             fn {_k, {msg, _}} -> msg end
           )

    assert Inkfish.Users.get_user!(admin1.id).is_admin
  end

  test "demoting an admin removes their wrap when another remains" do
    {admin1, pass1} = admin_fixture()
    {admin2, pass2} = admin_fixture()
    editor = insert(:user, is_admin: true)
    {:ok, :bootstrapped} = Secrets.on_admin_login(admin1, pass1)
    {:ok, :wrapped} = Secrets.on_admin_login(admin2, pass2)

    assert {:ok, updated} =
             Inkfish.Users.admin_update_user(
               admin2,
               %{"is_admin" => false},
               editor
             )

    refute updated.is_admin
    assert Secrets.get_wrap(admin2.id) == nil
  end

  test "deleting the last wrapped admin is refused" do
    {admin, pass} = admin_fixture()
    {:ok, :bootstrapped} = Secrets.on_admin_login(admin, pass)

    assert {:error, msg} = Inkfish.Users.delete_user(admin)
    assert msg =~ "last admin with a wrapped secret key"
    assert Inkfish.Users.get_user!(admin.id)
  end

  test "a password change with no wrap while locked is a no-op, not an error" do
    {admin, _pass} = admin_fixture()

    # A second admin bootstraps so the first has no wrap and the store is locked.
    {admin2, pass2} = admin_fixture()
    {:ok, :bootstrapped} = Secrets.on_admin_login(admin2, pass2)
    :ok = Inkfish.Secrets.Server.lock()

    assert Secrets.get_wrap(admin.id) == nil

    assert {:ok, :no_wrap} =
             Secrets.on_password_changed(admin, "newpassword1234")
  end

  test "a password change with a wrap while locked reports locked" do
    {admin, pass} = admin_fixture()
    {:ok, :bootstrapped} = Secrets.on_admin_login(admin, pass)
    :ok = Inkfish.Secrets.Server.lock()

    assert {:error, :locked} =
             Secrets.on_password_changed(admin, "newpassword1234")
  end

  test "a concurrent bootstrap does not clobber an existing store" do
    {admin1, pass1} = admin_fixture()
    {admin2, pass2} = admin_fixture()
    {:ok, :bootstrapped} = Secrets.on_admin_login(admin1, pass1)
    :ok = Secrets.put("canvas_api_key", "keep-me")

    # Simulate the race: the store exists but admin2 sees no wrap and a locked
    # server. Initializing again must fail rather than wipe the store.
    :ok = Inkfish.Secrets.Server.lock()

    assert {:error, :exists} =
             Inkfish.Secrets.Server.initialize(Secrets.Crypto.random_key())

    assert {:ok, :locked_no_wrap} = Secrets.on_admin_login(admin2, pass2)

    assert {:ok, :unlocked} = Secrets.on_admin_login(admin1, pass1)
    assert {:ok, "keep-me"} = Secrets.get("canvas_api_key")
  end

  test "a lost bootstrap race returns race_lost" do
    import Mimic
    Mimic.copy(Inkfish.Secrets.Store)

    {admin1, pass1} = admin_fixture()
    {admin2, pass2} = admin_fixture()
    {:ok, :bootstrapped} = Secrets.on_admin_login(admin1, pass1)
    :ok = Secrets.put("canvas_api_key", "keep-me")
    # Clear the wraps so `store_initialized?/0` depends only on the store file
    # (which the stub below hides); admin2 has no wrap, so its login takes the
    # bootstrap branch.
    Inkfish.Repo.delete_all(Inkfish.Secrets.SecretKeyWrap)
    :ok = Inkfish.Secrets.Server.lock()

    # Simulate the race window explicitly. `store_initialized?/0` runs in this
    # process and must see "no store yet" so the bootstrap branch is taken, but
    # by the time `Server.initialize/1` runs (in the Server process) the file is
    # there and it must refuse with :exists rather than wipe the secrets.
    {:ok, before_doc} = Inkfish.Secrets.Store.load()

    {:ok, counter} = Agent.start_link(fn -> 0 end)

    stub(Inkfish.Secrets.Store, :exists?, fn ->
      Agent.get_and_update(counter, fn n -> {n > 0, n + 1} end)
    end)

    # Mimic's private mode only applies stubs to the process that set them, so
    # the Server process needs an explicit allowance for the second call.
    Mimic.allow(Inkfish.Secrets.Store, self(), Inkfish.Secrets.Server)

    assert {:ok, :race_lost} = Secrets.on_admin_login(admin2, pass2)

    # The existing store was not clobbered: a fresh bootstrap would have
    # replaced the key check and started with no secrets. (The wraps were
    # deleted above, so admin1 cannot unlock here; the file is the evidence.)
    assert {:ok, after_doc} = Inkfish.Secrets.Store.load()
    assert after_doc.key_check == before_doc.key_check
    assert Map.has_key?(after_doc.secrets, "canvas_api_key")
  end

  test "rotation rolls the store back when the wrap transaction fails" do
    import Mimic
    Mimic.copy(Inkfish.Repo)

    {admin, pass} = admin_fixture()
    {:ok, :bootstrapped} = Secrets.on_admin_login(admin, pass)
    :ok = Secrets.put("canvas_api_key", "value")

    stub(Inkfish.Repo, :transaction, fn _ -> {:error, :db_down} end)

    assert {:error, {:wrap_update_failed, :db_down}} =
             Secrets.rotate(admin, pass)

    # The store is back under the old key and the old wrap still opens it.
    assert {:ok, "value"} = Secrets.get("canvas_api_key")
    assert Secrets.get_wrap(admin.id) != nil

    :ok = Inkfish.Secrets.Server.lock()
    assert {:ok, :unlocked} = Secrets.on_admin_login(admin, pass)
    assert {:ok, "value"} = Secrets.get("canvas_api_key")
  end

  test "rotation rolls the store back when the wrap transaction raises" do
    import Mimic
    Mimic.copy(Inkfish.Repo)

    {admin, pass} = admin_fixture()
    {:ok, :bootstrapped} = Secrets.on_admin_login(admin, pass)
    :ok = Secrets.put("canvas_api_key", "value")

    stub(Inkfish.Repo, :transaction, fn _ -> raise "db down" end)

    assert {:error, {:wrap_update_failed, {:exception, _message}}} =
             Secrets.rotate(admin, pass)

    assert {:ok, "value"} = Secrets.get("canvas_api_key")
    :ok = Inkfish.Secrets.Server.lock()
    assert {:ok, :unlocked} = Secrets.on_admin_login(admin, pass)
  end

  test "rotation reports both failures when the rollback also fails" do
    import Mimic
    Mimic.copy(Inkfish.Repo)
    Mimic.copy(Inkfish.Secrets.Server)

    {admin, pass} = admin_fixture()
    {:ok, :bootstrapped} = Secrets.on_admin_login(admin, pass)
    :ok = Secrets.put("canvas_api_key", "value")

    # The wrap transaction fails, and the attempt to rotate the store back to
    # the old key fails too. Both reasons must be reported so the caller can
    # tell the operator the store is now under a key no wrap can open.
    stub(Inkfish.Repo, :transaction, fn _ -> {:error, :db_down} end)

    stub(Inkfish.Secrets.Server, :rotate, fn key ->
      n = Process.get(:secret_rotate_calls, 0)
      Process.put(:secret_rotate_calls, n + 1)

      if n == 0 do
        Mimic.call_original(Inkfish.Secrets.Server, :rotate, [key])
      else
        {:error, :disk_full}
      end
    end)

    assert {:error,
            {:wrap_update_failed_and_rollback_failed, :db_down, :disk_full}} =
             Secrets.rotate(admin, pass)
  end
end

defmodule Hris.Setting do
  @moduledoc """
  Setting System Admin (Sprint 10): manajemen pengguna, role custom
  + matriks izin, persetujuan registrasi, audit.

  Semua fungsi mutasi memeriksa actor adalah System Admin aktif di
  context (bukan hanya LiveView). Guard: minimal satu System Admin
  aktif selalu ada; akun sendiri tidak bisa dinonaktifkan/diturunkan
  role-nya; izin System Admin tidak bisa dikurangi.
  """

  import Ecto.Query

  alias Hris.Accounts.{Role, RolePermission, User, UserToken}
  alias Hris.Authorization
  alias Hris.Employees.Employee
  alias Hris.Repo
  alias Hris.Setting.AuditLog

  ## Baca

  def list_users(opts \\ []) do
    search = Keyword.get(opts, :search, "")
    role_id = Keyword.get(opts, :role_id)
    status = Keyword.get(opts, :status)

    query =
      from u in User,
        left_join: e in Employee,
        on: e.user_id == u.id,
        order_by: [asc: u.email],
        preload: [:role],
        select_merge: %{employee_name: e.name, employee_code: e.employee_code}

    query =
      if search in [nil, ""] do
        query
      else
        pattern = "%#{String.downcase(search)}%"
        where(query, [u], ilike(u.email, ^pattern))
      end

    query = if role_id in [nil, ""], do: query, else: where(query, [u], u.role_id == ^role_id)
    query = if status in [nil, ""], do: query, else: where(query, [u], u.status == ^status)

    Repo.all(query)
  end

  def pending_registrations do
    Repo.all(
      from u in User,
        where: u.status == "menunggu_persetujuan",
        order_by: [asc: u.inserted_at],
        preload: [:role]
    )
  end

  def pending_count do
    Repo.aggregate(from(u in User, where: u.status == "menunggu_persetujuan"), :count)
  end

  def list_audit_logs(limit \\ 100) do
    Repo.all(
      from a in AuditLog,
        order_by: [desc: a.inserted_at, desc: a.id],
        limit: ^limit,
        preload: [:actor]
    )
  end

  def last_login_at(user_id) do
    Repo.one(
      from t in UserToken,
        where: t.user_id == ^user_id and t.context == "session",
        select: max(t.authenticated_at)
    )
  end

  @doc "Peta user_id => login terakhir (authenticated_at sesi terbaru), untuk tabel Pengguna."
  def last_logins do
    Repo.all(
      from t in UserToken,
        where: t.context == "session" and not is_nil(t.authenticated_at),
        group_by: t.user_id,
        select: {t.user_id, max(t.authenticated_at)}
    )
    |> Map.new()
  end

  ## Pengguna

  @doc "Buat akun oleh System Admin: aktif, terkonfirmasi, password sementara wajib ganti."
  def create_user(actor, attrs) do
    role_id = parse_id(attrs["role_id"] || attrs[:role_id])

    with :ok <- ensure_admin(actor),
         :ok <- ensure_role_exists(role_id) do
      employee_id = parse_id(attrs["employee_id"] || attrs[:employee_id])

      attrs =
        attrs
        |> Map.put("password_confirmation", attrs["password"] || attrs[:password])

      Repo.transaction(fn ->
        user =
          %User{
            role_id: role_id,
            status: "aktif",
            must_change_password: true,
            confirmed_at: DateTime.utc_now(:second)
          }
          |> User.registration_changeset(attrs)

        case Repo.insert(user) do
          {:ok, user} ->
            with :ok <- link_employee_in_tx(user, employee_id) do
              audit!(actor, "user.create", user.email, %{
                "role" => role_slug(role_id),
                "status" => "aktif"
              })

              Repo.preload(user, :role)
            else
              {:error, reason} -> Repo.rollback(reason)
            end

          {:error, changeset} ->
            Repo.rollback(changeset)
        end
      end)
      |> unwrap_tx()
    end
  end

  def change_user_role(actor, %User{} = user, role_id) do
    role_id = parse_id(role_id)

    with :ok <- ensure_admin(actor),
         :ok <- ensure_role_exists(role_id),
         :ok <- ensure_not_self(actor, user, :cannot_change_own_role),
         :ok <- ensure_not_last_admin(user, role_id: role_id) do
      old_slug = Authorization.role_slug(user)

      case user |> User.role_id_changeset(%{role_id: role_id}) |> Repo.update() do
        {:ok, updated} ->
          audit!(actor, "user.role", updated.email, %{
            "from" => old_slug,
            "to" => role_slug(role_id)
          })

          {:ok, Repo.preload(updated, :role)}

        error ->
          error
      end
    end
  end

  def set_user_status(actor, %User{} = user, status)
      when status in ["aktif", "nonaktif"] do
    with :ok <- ensure_admin(actor) do
      do_set_user_status(actor, user, status, %{})
    end
  end

  @doc """
  Nonaktifkan akun dari offboarding (FR-16 Sprint 18 §5.3): jalur
  Setting yang sama (status `nonaktif`, token sesi terhapus,
  guard akun sendiri + System Admin aktif terakhir, audit
  `user.status`), tetapi otorisasinya pemegang
  `offboarding.manage` (HR) atau System Admin — bukan hanya
  System Admin seperti layar Setting. Pengaktifan kembali tetap
  hanya lewat Setting.
  """
  def deactivate_user_for_offboarding(actor, %User{} = user) do
    if Authorization.can?(actor, "offboarding.manage") do
      do_set_user_status(actor, user, "nonaktif", %{"via" => "offboarding"})
    else
      {:error, :unauthorized}
    end
  end

  defp do_set_user_status(actor, %User{} = user, status, audit_extra) do
    with :ok <- ensure_not_self(actor, user, :cannot_change_own_status),
         :ok <- ensure_not_last_admin(user, status: status) do
      case user |> User.status_changeset(%{status: status}) |> Repo.update() do
        {:ok, updated} ->
          tokens = if status == "nonaktif", do: delete_tokens(updated), else: []

          audit!(
            actor,
            "user.status",
            updated.email,
            Map.merge(%{"from" => user.status, "to" => status}, audit_extra)
          )

          {:ok, Repo.preload(updated, :role), tokens}

        error ->
          error
      end
    end
  end

  @doc "Reset password sementara oleh admin; sesi lama diputus."
  def reset_password(actor, %User{} = user, password) do
    with :ok <- ensure_admin(actor),
         :ok <- ensure_not_self(actor, user, :cannot_reset_own_password) do
      changeset =
        user
        |> User.password_changeset(%{password: password, password_confirmation: password})
        |> Ecto.Changeset.put_change(:must_change_password, true)

      case Repo.update(changeset) do
        {:ok, updated} ->
          tokens = delete_tokens(updated)
          audit!(actor, "user.reset_password", updated.email, %{"must_change_password" => true})
          {:ok, Repo.preload(updated, :role), tokens}

        error ->
          error
      end
    end
  end

  def link_employee(actor, %User{} = user, employee_id) do
    with :ok <- ensure_admin(actor) do
      Repo.transaction(fn ->
        case link_employee_in_tx(user, parse_id(employee_id)) do
          :ok ->
            audit!(actor, "user.link_employee", user.email, %{
              "employee_id" => parse_id(employee_id)
            })

            Repo.preload(user, :role)

          {:error, reason} ->
            Repo.rollback(reason)
        end
      end)
      |> unwrap_tx()
    end
  end

  def unlink_employee(actor, %User{} = user) do
    with :ok <- ensure_admin(actor) do
      Repo.update_all(from(e in Employee, where: e.user_id == ^user.id), set: [user_id: nil])
      audit!(actor, "user.unlink_employee", user.email, %{})
      {:ok, Repo.preload(user, :role)}
    end
  end

  ## Persetujuan registrasi

  def approve_registration(actor, %User{status: "menunggu_persetujuan"} = user, attrs) do
    role_id = parse_id(attrs["role_id"] || attrs[:role_id])
    employee_id = parse_id(attrs["employee_id"] || attrs[:employee_id])

    with :ok <- ensure_admin(actor),
         :ok <- ensure_role_exists(role_id || user.role_id) do
      Repo.transaction(fn ->
        changeset =
          user
          |> Ecto.Changeset.change(%{
            status: "aktif",
            role_id: role_id || user.role_id,
            confirmed_at: user.confirmed_at || DateTime.utc_now(:second)
          })

        case Repo.update(changeset) do
          {:ok, updated} ->
            case link_employee_in_tx(updated, employee_id) do
              :ok ->
                audit!(actor, "registration.approve", updated.email, %{
                  "role" => role_slug(updated.role_id),
                  "employee_id" => employee_id
                })

                Repo.preload(updated, :role)

              {:error, reason} ->
                Repo.rollback(reason)
            end

          {:error, changeset} ->
            Repo.rollback(changeset)
        end
      end)
      |> unwrap_tx()
    end
  end

  def approve_registration(_actor, %User{}, _attrs), do: {:error, :not_pending}

  def reject_registration(actor, %User{status: "menunggu_persetujuan"} = user) do
    with :ok <- ensure_admin(actor),
         {:ok, updated} <- user |> User.status_changeset(%{status: "ditolak"}) |> Repo.update() do
      tokens = delete_tokens(updated)

      audit!(actor, "registration.reject", updated.email, %{
        "from" => "menunggu_persetujuan",
        "to" => "ditolak"
      })

      {:ok, Repo.preload(updated, :role), tokens}
    end
  end

  def reject_registration(_actor, %User{}), do: {:error, :not_pending}

  ## Role & matriks izin

  def create_role(actor, attrs) do
    with :ok <- ensure_admin(actor),
         {:ok, role} <- %Role{} |> Role.changeset(attrs) |> Repo.insert() do
      audit!(actor, "role.create", role.slug, %{"name" => role.name})
      {:ok, Repo.preload(role, :permissions)}
    end
  end

  def update_role(actor, %Role{} = role, attrs) do
    with :ok <- ensure_admin(actor),
         :ok <- ensure_role_editable(role, attrs) do
      case role |> Role.changeset(attrs) |> Repo.update() do
        {:ok, updated} ->
          audit!(actor, "role.update", updated.slug, %{"name" => updated.name})
          {:ok, Repo.preload(updated, :permissions)}

        error ->
          error
      end
    end
  end

  def delete_role(actor, %Role{} = role) do
    with :ok <- ensure_admin(actor),
         :ok <- ensure_not_builtin(role),
         :ok <- ensure_role_unused(role),
         {:ok, deleted} <- Repo.delete(role) do
      audit!(actor, "role.delete", deleted.slug, %{"name" => deleted.name})
      {:ok, deleted}
    end
  end

  @doc "Set matriks izin satu role. Izin System Admin tidak bisa dikurangi."
  def set_role_permissions(actor, %Role{} = role, permission_keys) do
    keys =
      permission_keys
      |> List.wrap()
      |> Enum.filter(&(&1 in Authorization.permission_keys()))
      |> Enum.uniq()

    with :ok <- ensure_admin(actor),
         :ok <- ensure_permissions_editable(role, keys) do
      old_keys =
        Repo.all(from rp in RolePermission, where: rp.role_id == ^role.id, select: rp.permission)

      Repo.transaction(fn ->
        Repo.delete_all(from rp in RolePermission, where: rp.role_id == ^role.id)

        for key <- keys do
          {:ok, _} =
            %RolePermission{}
            |> RolePermission.changeset(%{role_id: role.id, permission: key})
            |> Repo.insert()
        end

        audit!(actor, "role.permissions", role.slug, %{
          "from" => Enum.sort(old_keys),
          "to" => Enum.sort(keys)
        })

        Repo.preload(role, :permissions, force: true)
      end)
      |> unwrap_tx()
    end
  end

  ## Guard & helper

  def ensure_admin(actor) do
    if actor && actor.status == "aktif" && Authorization.system_admin?(actor) do
      :ok
    else
      {:error, :unauthorized}
    end
  end

  # Role kosong/tidak dikenal ditolak bersih, bukan crash FK database.
  defp ensure_role_exists(nil), do: {:error, :role_required}

  defp ensure_role_exists(role_id) do
    if Repo.exists?(from r in Role, where: r.id == ^role_id),
      do: :ok,
      else: {:error, :role_not_found}
  end

  defp ensure_not_self(actor, user, error) do
    if actor.id == user.id, do: {:error, error}, else: :ok
  end

  # Minimal satu System Admin aktif: menolak menurunkan role /
  # menonaktifkan System Admin aktif terakhir.
  defp ensure_not_last_admin(user, change) do
    demoting? =
      case Keyword.get(change, :role_id) do
        nil -> false
        role_id -> role_slug(role_id) != "system_admin"
      end

    deactivating? = Keyword.get(change, :status) == "nonaktif"

    if (demoting? or deactivating?) && Authorization.system_admin?(user) &&
         user.status == "aktif" && active_admin_count() <= 1 do
      {:error, :last_system_admin}
    else
      :ok
    end
  end

  def active_admin_count do
    Repo.one(
      from u in User,
        join: r in Role,
        on: r.id == u.role_id,
        where: r.slug == "system_admin" and u.status == "aktif",
        select: count(u.id)
    )
  end

  defp ensure_role_editable(%Role{builtin: true, slug: slug}, attrs) do
    new_slug = attrs["slug"] || attrs[:slug]
    if new_slug && new_slug != slug, do: {:error, :builtin_role_slug_locked}, else: :ok
  end

  defp ensure_role_editable(_role, _attrs), do: :ok

  defp ensure_not_builtin(%Role{builtin: true}), do: {:error, :builtin_role}
  defp ensure_not_builtin(_role), do: :ok

  defp ensure_role_unused(role) do
    if Repo.exists?(from u in User, where: u.role_id == ^role.id) do
      {:error, :role_in_use}
    else
      :ok
    end
  end

  defp ensure_permissions_editable(%Role{slug: "system_admin"}, keys) do
    if Enum.sort(keys) == Enum.sort(Authorization.permission_keys()) do
      :ok
    else
      {:error, :system_admin_permissions_locked}
    end
  end

  defp ensure_permissions_editable(_role, _keys), do: :ok

  defp link_employee_in_tx(_user, nil), do: :ok

  defp link_employee_in_tx(user, employee_id) do
    case Repo.get(Employee, employee_id) do
      nil ->
        {:error, :employee_not_found}

      %Employee{user_id: existing} when not is_nil(existing) and existing != user.id ->
        {:error, :employee_already_linked}

      employee ->
        # Putus tautan lama user ini dari karyawan lain, lalu tautkan.
        Repo.update_all(
          from(e in Employee, where: e.user_id == ^user.id and e.id != ^employee.id),
          set: [user_id: nil]
        )

        case employee |> Ecto.Changeset.change(%{user_id: user.id}) |> Repo.update() do
          {:ok, _} -> :ok
          {:error, changeset} -> {:error, changeset}
        end
    end
  end

  defp delete_tokens(user) do
    tokens = Repo.all_by(UserToken, user_id: user.id)
    Repo.delete_all(from t in UserToken, where: t.id in ^Enum.map(tokens, & &1.id))
    tokens
  end

  defp audit!(actor, action, target, detail) do
    {:ok, _} =
      %AuditLog{}
      |> AuditLog.changeset(%{
        actor_id: actor && actor.id,
        action: action,
        target: target,
        detail: detail
      })
      |> Repo.insert()

    :ok
  end

  defp role_slug(nil), do: nil
  defp role_slug(role_id), do: Repo.one(from r in Role, where: r.id == ^role_id, select: r.slug)

  defp parse_id(nil), do: nil
  defp parse_id(""), do: nil
  defp parse_id(id) when is_integer(id), do: id

  defp parse_id(id) when is_binary(id) do
    case Integer.parse(id) do
      {int, ""} -> int
      _ -> nil
    end
  end

  defp unwrap_tx({:ok, result}), do: {:ok, result}
  defp unwrap_tx({:error, reason}), do: {:error, reason}
end

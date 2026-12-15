defmodule Hris.Roles do
  @moduledoc """
  Role RBAC (Sprint 10): seed role bawaan idempoten + lookup.
  Matriks izin diatur lewat Hris.Setting (System Admin saja).
  """

  import Ecto.Query

  alias Hris.Accounts.{Role, RolePermission}
  alias Hris.Authorization
  alias Hris.Repo

  def list_roles do
    Repo.all(from r in Role, order_by: [desc: r.builtin, asc: r.name], preload: [:permissions])
  end

  def get_role!(id), do: Role |> Repo.get!(id) |> Repo.preload(:permissions)

  def get_role_by_slug(slug) do
    case Repo.get_by(Role, slug: slug) do
      nil -> nil
      role -> Repo.preload(role, :permissions)
    end
  end

  def get_role_by_slug!(slug),
    do: slug |> get_role_by_slug() |> tap(&(&1 || raise("role tidak ditemukan: #{slug}")))

  @doc """
  Seed role bawaan + izin bawaannya, idempoten. Izin bawaan HANYA
  diisi saat role pertama kali dibuat: bootstrap berjalan setiap boot
  dan registrasi memanggil ini juga, jadi mengisi ulang izin role yang
  sudah ada akan mengembalikan izin yang sengaja dicabut System Admin
  dari matriks (mis. HR). Role yang sudah ada tidak disentuh sama
  sekali. (Migrasi Sprint 10 sudah men-seed role + izin di database
  lama; fungsi ini jaring pengaman untuk database kosong.)
  """
  def seed_builtin! do
    Enum.map(Authorization.builtin_roles(), fn {slug, name} ->
      role =
        case Repo.get_by(Role, slug: slug) do
          nil ->
            {:ok, role} =
              %Role{builtin: true}
              |> Role.changeset(%{name: name, slug: slug})
              |> Repo.insert()

            for permission <- Authorization.default_permissions(slug) do
              %RolePermission{}
              |> RolePermission.changeset(%{role_id: role.id, permission: permission})
              |> Repo.insert(on_conflict: :nothing, conflict_target: [:role_id, :permission])
            end

            role

          role ->
            role
        end

      Repo.preload(role, :permissions)
    end)
  end
end

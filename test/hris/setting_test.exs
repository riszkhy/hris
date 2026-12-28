defmodule Hris.SettingTest do
  use Hris.DataCase, async: false

  import Hris.AccountsFixtures
  import Hris.EmployeesFixtures

  alias Hris.{Accounts, Authorization, Roles, Setting}

  defp admin, do: user_with_role_fixture("system_admin")

  test "seed bawaan idempoten: HR live semua izin kecuali payroll.approve + payroll.rates (Sprint 22 tidak disisipkan migrasi), atasan/karyawan hanya k3.report" do
    Roles.seed_builtin!()
    Roles.seed_builtin!()

    hr = Roles.get_role_by_slug!("hr")

    # Sprint 22 FR-20: HR bawaan tanpa payroll.approve (maker-checker).
    assert Enum.sort(Enum.map(hr.permissions, & &1.permission)) ==
             Enum.sort(Authorization.permission_keys() -- ["payroll.approve", "payroll.rates"])

    assert length(Authorization.permission_keys()) == 43

    assert Enum.map(Roles.get_role_by_slug!("atasan").permissions, & &1.permission) == [
             "k3.report"
           ]

    assert Enum.map(Roles.get_role_by_slug!("karyawan").permissions, & &1.permission) == [
             "k3.report"
           ]

    assert length(Roles.list_roles()) >= 4
  end

  test "can? System Admin semua, HR sesuai matriks, nonaktif tidak bisa" do
    admin = admin()
    hr = user_with_role_fixture("hr")
    karyawan = user_with_role_fixture("karyawan")

    assert Authorization.can?(admin, "setting.manage")
    assert Authorization.can?(admin, "payroll.publish")
    assert Authorization.can?(hr, "payroll.publish")
    refute Authorization.can?(hr, "setting.manage")
    refute Authorization.can?(karyawan, "employees.view")
    refute Authorization.can?(%{hr | status: "nonaktif"}, "employees.view")
  end

  test "role custom + matriks: izin diberikan dan dicabut, audit tercatat" do
    admin = admin()

    {:ok, role} =
      Setting.create_role(admin, %{"name" => "Payroll Saja", "slug" => "payroll_saja"})

    {:ok, role} =
      Setting.set_role_permissions(admin, role, ["payroll.view", "payroll.publish", "tidak.ada"])

    assert Enum.sort(Enum.map(role.permissions, & &1.permission)) == [
             "payroll.publish",
             "payroll.view"
           ]

    user = user_with_role_fixture("payroll_saja")
    assert Authorization.can?(user, "payroll.view")
    refute Authorization.can?(user, "employees.view")

    {:ok, _} = Setting.set_role_permissions(admin, role, [])
    refute Authorization.can?(Accounts.get_user!(user.id), "payroll.view")

    actions = Enum.map(Setting.list_audit_logs(), & &1.action)
    assert "role.create" in actions
    assert "role.permissions" in actions
  end

  test "izin System Admin tidak bisa dikurangi, role bawaan tidak bisa dihapus" do
    admin = admin()
    sys = Roles.get_role_by_slug!("system_admin")

    assert {:error, :system_admin_permissions_locked} =
             Setting.set_role_permissions(admin, sys, ["dashboard.view"])

    assert {:error, :builtin_role} = Setting.delete_role(admin, Roles.get_role_by_slug!("hr"))
  end

  test "role custom terpakai tidak bisa dihapus" do
    admin = admin()
    {:ok, role} = Setting.create_role(admin, %{"name" => "Auditor", "slug" => "auditor"})
    _user = user_with_role_fixture("auditor")
    assert {:error, :role_in_use} = Setting.delete_role(admin, role)
  end

  test "buat akun: aktif, wajib ganti password, tautan karyawan, audit" do
    admin = admin()
    employee = employee_fixture()
    hr_role = Roles.get_role_by_slug!("hr")

    {:ok, user} =
      Setting.create_user(admin, %{
        "email" => "hr.baru@example.com",
        "password" => "password-sementara",
        "role_id" => hr_role.id,
        "employee_id" => employee.id
      })

    assert user.status == "aktif"
    assert user.must_change_password
    assert user.confirmed_at
    assert user.role.slug == "hr"
    assert Hris.Employees.get_employee!(employee.id).user_id == user.id
    assert Accounts.get_user_by_email_and_password(user.email, "password-sementara")
    assert "user.create" in Enum.map(Setting.list_audit_logs(), & &1.action)
  end

  test "HR tidak bisa memakai Setting sama sekali" do
    hr = user_with_role_fixture("hr")
    other = user_fixture()
    assert {:error, :unauthorized} = Setting.create_role(hr, %{"name" => "X", "slug" => "x_role"})
    assert {:error, :unauthorized} = Setting.set_user_status(hr, other, "nonaktif")
    assert {:error, :unauthorized} = Setting.reset_password(hr, other, "password-sementara")
  end

  test "nonaktifkan memutus sesi dan login ditolak status; aktifkan lagi" do
    admin = admin()
    user = user_fixture()
    token = Accounts.generate_user_session_token(user)
    assert Accounts.get_user_by_session_token(token)

    {:ok, updated, tokens} = Setting.set_user_status(admin, user, "nonaktif")
    assert updated.status == "nonaktif"
    assert tokens != []
    assert Accounts.get_user_by_session_token(token) == nil

    {:ok, reactivated, []} = Setting.set_user_status(admin, updated, "aktif")
    assert reactivated.status == "aktif"
  end

  test "reset password sementara wajib ganti dan sesi lama diputus" do
    admin = admin()
    user = user_fixture()
    token = Accounts.generate_user_session_token(user)

    {:ok, updated, _tokens} = Setting.reset_password(admin, user, "password-baru-sementara")
    assert updated.must_change_password
    assert Accounts.get_user_by_session_token(token) == nil
    assert Accounts.get_user_by_email_and_password(user.email, "password-baru-sementara")

    {:ok, changed} =
      Accounts.change_own_password(updated, %{
        password: "password-final-saya",
        password_confirmation: "password-final-saya"
      })

    refute changed.must_change_password
  end

  test "minimal satu System Admin aktif: terakhir tidak bisa diturunkan/dinonaktifkan oleh admin lain" do
    admin = admin()
    other_admin = admin()
    hr_role = Roles.get_role_by_slug!("hr")

    # Dua admin: satu boleh diturunkan.
    assert {:ok, _} = Setting.change_user_role(admin, other_admin, hr_role.id)
    assert Setting.active_admin_count() == 1

    # Admin terakhir: dirinya terkunci, dan tidak ada admin lain yang bisa menurunkannya
    # (actor harus admin; user HR ditolak unauthorized lebih dulu).
    assert {:error, :cannot_change_own_role} = Setting.change_user_role(admin, admin, hr_role.id)
    assert {:error, :cannot_change_own_status} = Setting.set_user_status(admin, admin, "nonaktif")
  end

  test "persetujuan registrasi: approve tetapkan role+tautan, reject lalu daftar ulang" do
    admin = admin()
    employee = employee_fixture()

    {:ok, pending} =
      Accounts.register_user(%{
        email: "pendaftar@example.com",
        password: "password-pendaftar",
        password_confirmation: "password-pendaftar"
      })

    assert pending.status == "menunggu_persetujuan"
    assert Setting.pending_count() == 1

    atasan = Roles.get_role_by_slug!("atasan")

    {:ok, approved} =
      Setting.approve_registration(admin, pending, %{
        "role_id" => atasan.id,
        "employee_id" => employee.id
      })

    assert approved.status == "aktif"
    assert approved.role.slug == "atasan"
    assert Hris.Employees.get_employee!(employee.id).user_id == approved.id

    {:ok, pending2} =
      Accounts.register_user(%{
        email: "ditolak@example.com",
        password: "password-pendaftar",
        password_confirmation: "password-pendaftar"
      })

    {:ok, rejected, _} = Setting.reject_registration(admin, pending2)
    assert rejected.status == "ditolak"

    # Email ditolak boleh daftar ulang.
    {:ok, again} =
      Accounts.register_user(%{
        email: "ditolak@example.com",
        password: "password-pendaftar2",
        password_confirmation: "password-pendaftar2"
      })

    assert again.status == "menunggu_persetujuan"
    assert again.id != rejected.id
  end

  test "seed ulang tidak mengembalikan izin HR yang dicabut System Admin" do
    admin = admin()
    hr_role = Roles.get_role_by_slug!("hr")
    kept = Authorization.permission_keys() -- ["payroll.publish"]

    {:ok, _} = Setting.set_role_permissions(admin, hr_role, kept)

    # Bootstrap setiap boot + registrasi memanggil seed_builtin!;
    # izin yang dicabut harus tetap tercabut.
    Roles.seed_builtin!()
    Roles.seed_builtin!()

    permissions =
      Roles.get_role_by_slug!("hr").permissions |> Enum.map(& &1.permission)

    refute "payroll.publish" in permissions
    assert Enum.sort(permissions) == Enum.sort(kept)
  end

  test "role kosong/tidak dikenal ditolak bersih saat buat akun dan ubah role" do
    admin = admin()
    other = user_fixture()

    assert {:error, :role_required} =
             Setting.create_user(admin, %{
               "email" => "tanpa.role@example.com",
               "password" => "password-sementara",
               "role_id" => ""
             })

    assert {:error, :role_not_found} =
             Setting.create_user(admin, %{
               "email" => "role.ngawur@example.com",
               "password" => "password-sementara",
               "role_id" => 999_999
             })

    assert {:error, :role_required} = Setting.change_user_role(admin, other, "")
    assert {:error, :role_not_found} = Setting.change_user_role(admin, other, 999_999)
  end

  test "edit role custom nama+slug; slug bawaan terkunci" do
    admin = admin()
    {:ok, role} = Setting.create_role(admin, %{"name" => "Auditor", "slug" => "auditor"})

    {:ok, updated} =
      Setting.update_role(admin, role, %{"name" => "Auditor Internal", "slug" => "auditor_int"})

    assert updated.name == "Auditor Internal"
    assert updated.slug == "auditor_int"

    hr_role = Roles.get_role_by_slug!("hr")

    assert {:error, :builtin_role_slug_locked} =
             Setting.update_role(admin, hr_role, %{"name" => "HR", "slug" => "hr_baru"})

    assert {:ok, renamed} = Setting.update_role(admin, hr_role, %{"name" => "HRD"})
    assert renamed.name == "HRD"
    assert renamed.slug == "hr"
  end
end

defmodule HrisWeb.SettingLiveTest do
  use HrisWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Hris.AccountsFixtures
  import Hris.EmployeesFixtures

  alias Hris.{Accounts, Roles, Setting}

  test "HR dan karyawan tidak bisa membuka Setting server-side", %{conn: conn} do
    for role <- ["hr", "atasan", "karyawan"] do
      conn = log_in_user(build_conn(), user_with_role_fixture(role))

      assert {:error, {:redirect, %{to: "/", flash: flash}}} =
               live(conn, ~p"/setting/pengguna")

      assert flash["error"] =~ "System Admin"
    end

    _ = conn
  end

  test "System Admin melihat tab, antrean, matriks, audit; menu Setting tampil", %{conn: conn} do
    admin = user_with_role_fixture("system_admin")

    {:ok, pending} =
      Accounts.register_user(%{
        email: "antre@example.com",
        password: "password-pendaftar",
        password_confirmation: "password-pendaftar"
      })

    conn = log_in_user(conn, admin)
    {:ok, view, html} = live(conn, ~p"/setting/pengguna")
    assert html =~ "Setting"
    assert has_element?(view, "#pending-registrations")
    assert html =~ "antre@example.com"
    assert has_element?(view, "#sidebar-setting")
    assert has_element?(view, "#create-user-form")
    assert has_element?(view, "#users-table")
    # Proporsi tulisan: H1 jelas di atas H2, badge role tidak wrap,
    # header tabel kecil uppercase, status tampil sebagai badge
    assert has_element?(view, ".setting-page h1.text-3xl")
    assert html =~ "whitespace-nowrap"
    assert has_element?(view, "#users-table th.min-w-\\[16rem\\]")
    assert html =~ "uppercase tracking-wide"
    # Poles mobile: kartu HP berdampingan tabel desktop, ID tidak duplikat
    assert has_element?(view, "#pending-mobile-#{pending.id}")
    assert has_element?(view, "#approve-form-#{pending.id}-mobile")
    assert has_element?(view, "#user-mobile-#{admin.id}")
    assert has_element?(view, "#role-form-#{admin.id}-mobile")
    assert has_element?(view, "#reset-form-#{admin.id}-mobile")

    {:ok, view, html} = live(conn, ~p"/setting/peran")
    assert html =~ "System Admin"
    assert has_element?(view, "#create-role-form")

    {:ok, _view, html} = live(conn, ~p"/setting/audit")
    assert html =~ "Audit perubahan Setting"
  end

  test "approve registrasi dari UI", %{conn: conn} do
    admin = user_with_role_fixture("system_admin")

    {:ok, pending} =
      Accounts.register_user(%{
        email: "approve-ui@example.com",
        password: "password-pendaftar",
        password_confirmation: "password-pendaftar"
      })

    conn = log_in_user(conn, admin)
    {:ok, view, _html} = live(conn, ~p"/setting/pengguna")

    html =
      view
      |> form("#approve-form-#{pending.id}", %{})
      |> render_submit(%{
        "user_id" => to_string(pending.id),
        "role_id" => to_string(Roles.get_role_by_slug!("karyawan").id),
        "employee_id" => ""
      })

    assert html =~ "disetujui"
    assert Accounts.get_user!(pending.id).status == "aktif"
  end

  test "menu modul tampil sesuai izin custom, URL langsung tanpa izin ditolak", %{conn: conn} do
    admin = user_with_role_fixture("system_admin")

    {:ok, role} =
      Setting.create_role(admin, %{"name" => "Payroll Saja", "slug" => "payroll_saja_ui"})

    {:ok, _} = Setting.set_role_permissions(admin, role, ["payroll.view"])
    user = user_with_role_fixture("payroll_saja_ui")

    conn = log_in_user(conn, user)
    {:ok, _view, html} = live(conn, ~p"/hr/penggajian")
    assert html =~ "Penggajian"
    refute html =~ ~s(href="/hr/karyawan")

    assert {:error, {:redirect, %{to: "/", flash: flash}}} = live(conn, ~p"/hr/karyawan")
    assert flash["error"] =~ "tidak memiliki izin"
  end

  test "login menunggu persetujuan ditolak dengan pesan jelas", %{conn: conn} do
    {:ok, _pending} =
      Accounts.register_user(%{
        email: "belum-approve@example.com",
        password: "password-pendaftar",
        password_confirmation: "password-pendaftar"
      })

    conn =
      post(conn, ~p"/users/log-in", %{
        "user" => %{"email" => "belum-approve@example.com", "password" => "password-pendaftar"}
      })

    assert redirected_to(conn) == ~p"/users/log-in"
    assert Phoenix.Flash.get(conn.assigns.flash, :error) =~ "menunggu persetujuan"
  end

  test "login nonaktif ditolak", %{conn: conn} do
    admin = user_with_role_fixture("system_admin")
    user = user_fixture()
    {:ok, _, _} = Setting.set_user_status(admin, user, "nonaktif")

    conn =
      post(conn, ~p"/users/log-in", %{
        "user" => %{"email" => user.email, "password" => valid_user_password()}
      })

    assert redirected_to(conn) == ~p"/users/log-in"
    assert Phoenix.Flash.get(conn.assigns.flash, :error) =~ "tidak aktif"
  end

  test "must_change_password memaksa halaman ganti password", %{conn: conn} do
    admin = user_with_role_fixture("system_admin")
    hr_role = Roles.get_role_by_slug!("hr")

    {:ok, user} =
      Setting.create_user(admin, %{
        "email" => "wajib-ganti@example.com",
        "password" => "password-sementara",
        "role_id" => hr_role.id
      })

    conn = log_in_user(conn, user)

    assert {:error, {:redirect, %{to: "/users/ganti-password"}}} =
             live(conn, ~p"/beranda-saya")

    {:ok, view, html} = live(conn, ~p"/users/ganti-password")
    assert html =~ "Ganti Password"

    assert {:error, {:redirect, %{to: "/"}}} =
             view
             |> form("#change-password-form",
               user: %{
                 password: "password-final-saya",
                 password_confirmation: "password-final-saya"
               }
             )
             |> render_submit()

    refute Accounts.get_user!(user.id).must_change_password
  end
end

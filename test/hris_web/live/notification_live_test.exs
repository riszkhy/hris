defmodule HrisWeb.NotificationLiveTest do
  @moduledoc """
  Sprint 12 FR-10 UI: lonceng + badge desktop/mobile, badge
  bergerak via PubSub, halaman /notifikasi (daftar milik sendiri,
  filter, tandai dibaca/semuanya, klik navigasi, preferensi email),
  bagian Email notifikasi di Setting Audit.
  """
  use HrisWeb.ConnCase, async: false

  import Ecto.Query, warn: false
  import Phoenix.LiveViewTest
  import Hris.EmployeesFixtures
  import Hris.OvertimeFixtures, only: [supervisor_and_employee: 0, hr_user_and_employee: 0]

  alias Hris.Notifications
  alias Hris.Notifications.Notification
  alias Hris.Repo

  defp notify(user, overrides \\ %{}) do
    attrs =
      Map.merge(
        %{
          event_type: "overtime_pending_supervisor",
          category: "approval",
          title: "Pengajuan lembur menunggu persetujuan",
          body: "Pengajuan lembur Bawahan Uji menunggu persetujuan Anda.",
          path: "/atasan/lembur",
          entity_type: "overtime_request",
          entity_id: 1,
          dedupe_key: "overtime_pending_supervisor:#{System.unique_integer([:positive])}"
        },
        overrides
      )

    {:ok, %{created: 1}} = Notifications.notify([user.id], attrs)

    Repo.one!(
      from n in Notification,
        where: n.recipient_user_id == ^user.id,
        order_by: [desc: n.id],
        limit: 1
    )
  end

  test "tanpa login diarahkan ke login", %{conn: conn} do
    assert {:error, {:redirect, %{to: "/users/log-in"}}} = live(conn, ~p"/notifikasi")
  end

  test "lonceng desktop + mobile dengan badge; kosong tanpa badge", %{conn: conn} do
    user = user_with_role_fixture("karyawan")
    conn = log_in_user(conn, user)

    {:ok, view, _html} = live(conn, ~p"/beranda-saya")
    assert has_element?(view, "#sidebar-notifications")
    assert has_element?(view, "#mobile-notifications")
    refute has_element?(view, "#sidebar-notifications-badge")

    notify(user)
    notify(user)

    {:ok, view, html} = live(conn, ~p"/beranda-saya")
    assert has_element?(view, "#sidebar-notifications-badge", "2")
    assert has_element?(view, "#mobile-notifications-badge", "2")
    assert html =~ "Notifikasi, 2 belum dibaca"
  end

  test "badge bergerak via PubSub tanpa refresh", %{conn: conn} do
    user = user_with_role_fixture("karyawan")
    conn = log_in_user(conn, user)

    {:ok, view, _html} = live(conn, ~p"/beranda-saya")
    refute has_element?(view, "#sidebar-notifications-badge")

    notify(user)

    assert has_element?(view, "#sidebar-notifications-badge", "1")
    assert has_element?(view, "#mobile-notifications-badge", "1")
  end

  test "daftar hanya milik sendiri, filter, tandai semua dibaca", %{conn: conn} do
    user = user_with_role_fixture("karyawan")
    other = user_with_role_fixture("karyawan")
    mine = notify(user)
    _theirs = notify(other, %{title: "Notifikasi orang lain"})

    conn = log_in_user(conn, user)
    {:ok, view, html} = live(conn, ~p"/notifikasi")

    assert has_element?(view, "#notification-#{mine.id}")
    refute html =~ "Notifikasi orang lain"
    assert has_element?(view, "#unread-summary", "1 belum dibaca")
    assert has_element?(view, "#mark-all-read")

    view |> element("#mark-all-read") |> render_click()
    assert Notifications.unread_count(user.id) == 0
    refute has_element?(view, "#mark-all-read")

    view |> element("#filter-unread") |> render_click()
    assert has_element?(view, "#notifications-empty")

    view |> element("#filter-all") |> render_click()
    assert has_element?(view, "#notification-#{mine.id}")
  end

  test "keadaan kosong jujur", %{conn: conn} do
    user = user_with_role_fixture("karyawan")
    conn = log_in_user(conn, user)

    {:ok, view, html} = live(conn, ~p"/notifikasi")
    assert has_element?(view, "#notifications-empty")
    assert html =~ "Belum ada notifikasi."
  end

  test "klik notifikasi menandai dibaca lalu navigasi ke tautannya", %{conn: conn} do
    %{supervisor_user: supervisor_user, employee: employee} = supervisor_and_employee()

    {:ok, _request} =
      Hris.Overtime.create_request(employee, Hris.OvertimeFixtures.valid_overtime_attributes())

    [notification] =
      Repo.all(from n in Notification, where: n.recipient_user_id == ^supervisor_user.id)

    conn = log_in_user(conn, supervisor_user)
    {:ok, view, _html} = live(conn, ~p"/notifikasi")

    assert {:error, {:live_redirect, %{to: "/atasan/lembur"}}} =
             view |> element("#open-notification-#{notification.id}") |> render_click()

    assert Notifications.unread_count(supervisor_user.id) == 0
  end

  test "saklar preferensi email tersimpan; catatan mailer belum aktif tampil jujur", %{conn: conn} do
    previous = Application.get_env(:hris, Hris.Mailer)
    Application.put_env(:hris, Hris.Mailer, adapter: Swoosh.Adapters.Logger)
    on_exit(fn -> Application.put_env(:hris, Hris.Mailer, previous) end)

    user = user_with_role_fixture("karyawan")
    conn = log_in_user(conn, user)

    {:ok, view, html} = live(conn, ~p"/notifikasi")
    assert has_element?(view, "#email-preferences")
    assert has_element?(view, "#mailer-not-configured")
    assert html =~ "Email belum aktif di server"
    assert has_element?(view, "#email-preference-approval", "Aktif")
    assert has_element?(view, "#email-preference-sistem", "Aktif")

    view |> element("#email-preference-approval") |> render_click()
    assert has_element?(view, "#email-preference-approval", "Mati")
    refute Notifications.email_enabled?(user.id, "approval")
    assert Notifications.email_enabled?(user.id, "keputusan")
  end

  test "muat lagi 20 per halaman", %{conn: conn} do
    user = user_with_role_fixture("karyawan")
    for _ <- 1..21, do: notify(user)

    conn = log_in_user(conn, user)
    {:ok, view, _html} = live(conn, ~p"/notifikasi")
    assert has_element?(view, "#load-more-notifications")

    view |> element("#load-more-notifications") |> render_click()
    refute has_element?(view, "#load-more-notifications")
  end

  test "Setting Audit menampilkan bagian Email notifikasi", %{conn: conn} do
    admin = user_with_role_fixture("system_admin")
    %{hr_user: hr_user} = hr_user_and_employee()
    notify(hr_user)

    conn = log_in_user(conn, admin)
    {:ok, view, html} = live(conn, ~p"/setting/audit")

    assert html =~ "Email notifikasi"
    assert has_element?(view, "#email-audit-counts")
    assert has_element?(view, "#email-deliveries-table")
    assert html =~ hr_user.email
  end
end

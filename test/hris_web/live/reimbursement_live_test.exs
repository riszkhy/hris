defmodule HrisWeb.ReimbursementLiveTest do
  use HrisWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  import Hris.EmployeesFixtures
  import Hris.ReimbursementFixtures

  alias Hris.Reimbursements

  defp employee_with_user!(attrs \\ %{}) do
    user = user_with_role_fixture("karyawan")
    employee = employee_fixture(Map.merge(%{user_id: user.id}, attrs))
    {user, employee}
  end

  test "UAT-44 layar: karyawan ajukan berbukti -> atasan setujui -> HR sebagian -> belum cair", %{
    conn: conn
  } do
    hr = user_with_role_fixture("hr")
    {supervisor_user, supervisor} = employee_with_user!(%{name: "Atasan Live"})
    {user, employee} = employee_with_user!(%{name: "Karyawan Live", supervisor_id: supervisor.id})
    category = category_fixture()
    today = Hris.Attendance.jakarta_today()

    conn = log_in_user(conn, user)
    {:ok, view, _html} = live(conn, ~p"/klaim-saya")
    assert has_element?(view, "#claim-form")
    assert has_element?(view, "#employee-bottom-nav")

    upload =
      file_input(view, "#claim-form", :receipt, [
        %{
          name: "struk-live.pdf",
          content: "%PDF-1.7\nstruk live #{System.unique_integer([:positive])}\n%%EOF",
          type: "application/pdf"
        }
      ])

    render_upload(upload, "struk-live.pdf")

    view
    |> form("#claim-form", %{
      claim: %{
        category_id: category.id,
        expense_date: Date.to_iso8601(today),
        amount: "200000",
        purpose: "Transport ke pelanggan"
      }
    })
    |> render_submit()

    assert render(view) =~ "menunggu persetujuan atasan"
    assert [claim] = Reimbursements.list_for_employee(employee.id)
    assert claim.status == "menunggu_atasan"
    assert has_element?(view, "#claim-#{claim.id}")
    assert has_element?(view, "#claim-receipt-#{claim.id}")

    # Atasan menyetujui dari antrean bawahan.
    conn = log_in_user(build_conn(), supervisor_user)
    {:ok, view, _html} = live(conn, ~p"/atasan/klaim")
    assert has_element?(view, "#claim-#{claim.id}")
    view |> element("#approve-claim-#{claim.id}") |> render_click()
    assert render(view) =~ "lanjut menunggu persetujuan HR"
    assert Reimbursements.get_claim!(claim.id).status == "menunggu_hr"

    # HR menyetujui sebagian beralasan, jalur payroll.
    conn = log_in_user(build_conn(), hr)
    {:ok, view, _html} = live(conn, ~p"/hr/reimbursement")
    assert has_element?(view, "#hr-claim-queue")
    assert has_element?(view, "#category-config")
    assert has_element?(view, "#unduh-laporan-reimbursement")

    view
    |> form("#approve-hr-form-#{claim.id}", %{
      approved_amount: "180000",
      partial_reason: "Sebagian pribadi",
      payout_method: "payroll"
    })
    |> render_submit()

    assert render(view) =~ "cair via run payroll berikutnya"
    approved = Reimbursements.get_claim!(claim.id)
    assert approved.status == "disetujui"
    assert approved.approved_amount == 180_000
    assert has_element?(view, "#unpaid-claim-#{claim.id}")

    # Dashboard panel ringkas tampil untuk HR.
    {:ok, view, _html} = live(conn, ~p"/hr")
    assert has_element?(view, "#reimbursement-panel")
    assert render(view) =~ "1 disetujui belum cair"
  end

  test "akses panel HR ditolak karyawan; kategori + input atas nama + transfer manual lewat UI",
       %{
         conn: conn
       } do
    hr = user_with_role_fixture("hr")
    {user, _employee} = employee_with_user!()
    employee = employee_fixture(%{name: "Tanpa Akun Live"})
    category = category_fixture()

    conn = log_in_user(conn, user)

    assert {:error, {:redirect, %{to: "/", flash: flash}}} =
             live(conn, ~p"/hr/reimbursement")

    assert flash["error"] =~ "tidak memiliki izin"

    conn = log_in_user(build_conn(), hr)
    {:ok, view, _html} = live(conn, ~p"/hr/reimbursement")

    # Kategori baru lewat konfigurasi.
    view
    |> form("#category-form", %{
      category: %{
        name: "Parkir Live",
        max_per_claim: "",
        max_per_month: "",
        active: "true",
        taxable: "false",
        requires_supervisor: "false"
      }
    })
    |> render_submit()

    assert render(view) =~ "Parkir Live"
    assert render(view) =~ "tanpa batas"

    # Input atas nama karyawan tanpa akun.
    upload =
      file_input(view, "#on-behalf-form", :on_behalf_receipt, [
        %{
          name: "struk-atas-nama.pdf",
          content: "%PDF-1.7\natas nama #{System.unique_integer([:positive])}\n%%EOF",
          type: "application/pdf"
        }
      ])

    render_upload(upload, "struk-atas-nama.pdf")

    view
    |> form("#on-behalf-form", %{
      on_behalf: %{
        employee_id: employee.id,
        category_id: category.id,
        expense_date: Date.to_iso8601(Hris.Attendance.jakarta_today()),
        amount: "50000",
        purpose: "Bensin operasional"
      }
    })
    |> render_submit()

    assert render(view) =~ "ditandai diinput HR"
    assert [claim] = Reimbursements.list_for_employee(employee.id)
    assert claim.input_by_hr
    assert claim.status == "menunggu_hr"

    # Setujui transfer manual lalu tandai cair.
    view
    |> form("#approve-hr-form-#{claim.id}", %{
      approved_amount: "",
      partial_reason: "",
      payout_method: "transfer_manual"
    })
    |> render_submit()

    assert render(view) =~ "menunggu pencairan transfer manual"

    view |> element("#select-manual-payout-#{claim.id}") |> render_click()
    assert has_element?(view, "#manual-payout-form-#{claim.id}")

    view
    |> form("#manual-payout-form-#{claim.id}", %{
      manual_payout: %{
        paid_on: Date.to_iso8601(Hris.Attendance.jakarta_today()),
        payout_note: "Transfer bank"
      }
    })
    |> render_submit()

    assert render(view) =~ "ditandai cair via transfer manual"
    assert Reimbursements.get_claim!(claim.id).status == "cair"
  end

  test "beranda + profil memuat tautan Klaim Saya, bottom nav tetap ada", %{conn: conn} do
    {user, _employee} = employee_with_user!()
    conn = log_in_user(conn, user)

    {:ok, view, _html} = live(conn, ~p"/beranda-saya")
    assert has_element?(view, "#pending-claims-card")
    assert has_element?(view, "#beranda-claims-link")

    {:ok, view, _html} = live(conn, ~p"/profil-saya")
    assert has_element?(view, "#profile-claims-link")
  end
end

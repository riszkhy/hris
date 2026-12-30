defmodule HrisWeb.ReimbursementReceiptControllerTest do
  use HrisWeb.ConnCase, async: false

  import Hris.EmployeesFixtures
  import Hris.ReimbursementFixtures

  alias Hris.{Repo, Reimbursements}
  alias Hris.Reimbursements.AccessLog

  setup do
    hr = user_with_role_fixture("hr")
    supervisor_user = user_with_role_fixture("karyawan")
    supervisor = employee_fixture(%{name: "Atasan Bukti", user_id: supervisor_user.id})
    owner_user = user_with_role_fixture("karyawan")

    employee =
      employee_fixture(%{
        name: "Pemilik Bukti",
        user_id: owner_user.id,
        supervisor_id: supervisor.id
      })

    category = category_fixture()
    receipt = receipt_file("struk-bukti.pdf")

    {:ok, claim} =
      Reimbursements.create_claim(
        owner_user,
        employee,
        %{
          "category_id" => category.id,
          "expense_date" => Date.to_iso8601(Hris.Attendance.jakarta_today()),
          "amount" => 100_000,
          "purpose" => "Transport uji bukti"
        },
        receipt
      )

    %{
      hr: hr,
      supervisor_user: supervisor_user,
      owner_user: owner_user,
      claim: claim,
      receipt: receipt
    }
  end

  test "pemilik, atasan penyetuju, HR bisa lihat; audit sebelum byte + private no-store", ctx do
    for user <- [ctx.owner_user, ctx.supervisor_user, ctx.hr] do
      conn = build_conn() |> log_in_user(user) |> get(~p"/klaim/#{ctx.claim.id}/bukti")
      assert conn.status == 200
      assert conn.resp_body == ctx.receipt.binary
      assert get_resp_header(conn, "cache-control") == ["private, no-store"]
    end

    assert Repo.aggregate(AccessLog, :count) == 3
  end

  test "orang lain ditolak, tanpa login diarahkan, id tidak valid 404", ctx do
    other = user_with_role_fixture("karyawan")
    conn = build_conn() |> log_in_user(other) |> get(~p"/klaim/#{ctx.claim.id}/bukti")
    assert conn.status == 403

    conn = get(build_conn(), ~p"/klaim/#{ctx.claim.id}/bukti")
    assert conn.status in [302, 303]

    conn = build_conn() |> log_in_user(ctx.hr) |> get("/klaim/bukan-angka/bukti")
    assert conn.status == 404

    conn = build_conn() |> log_in_user(ctx.hr) |> get(~p"/klaim/#{ctx.claim.id}/bukti-transfer")
    assert conn.status == 404
  end
end

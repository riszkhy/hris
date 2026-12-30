defmodule HrisWeb.LoanFileControllerTest do
  use HrisWeb.ConnCase, async: false

  import Hris.EmployeesFixtures
  import Hris.LoanFixtures
  import Hris.ReimbursementFixtures, only: [receipt_file: 1]

  alias Hris.{Loans, Repo}
  alias Hris.Loans.AccessLog

  setup do
    hr = user_with_role_fixture("hr")
    supervisor_user = user_with_role_fixture("karyawan")
    supervisor = employee_fixture(%{name: "Atasan Kasbon", user_id: supervisor_user.id})
    owner_user = user_with_role_fixture("karyawan")

    employee =
      employee_fixture(%{
        name: "Pemilik Kasbon",
        user_id: owner_user.id,
        supervisor_id: supervisor.id
      })

    loan = loan_fixture(owner_user, employee)
    {:ok, loan} = Loans.review_loan(loan, user_with_role_fixture("hr"))
    {:ok, loan} = Loans.approve_loan(loan, user_with_role_fixture("finance"), %{})
    {:ok, loan} = Loans.upload_signature(loan, owner_user, receipt_file("tanda-tangan.pdf"))
    {:ok, loan} = Loans.agree_agreement(loan, owner_user)

    {:ok, loan} =
      Loans.disburse_loan(
        loan,
        hr,
        %{
          "disbursed_on" => Date.to_iso8601(Hris.Attendance.jakarta_today()),
          "disbursement_method" => "transfer"
        },
        receipt_file("bukti-cair.pdf")
      )

    {:ok, loan} =
      Loans.record_external_payment(
        loan,
        owner_user,
        %{
          "amount" => "100000",
          "paid_on" => Date.to_iso8601(Hris.Attendance.jakarta_today()),
          "method" => "tunai"
        },
        receipt_file("bukti-bayar.pdf")
      )

    repayment = Enum.find(Loans.get_loan!(loan.id).repayments, & &1.proof_storage_key)

    %{
      hr: hr,
      supervisor_user: supervisor_user,
      owner_user: owner_user,
      loan: loan,
      repayment: repayment
    }
  end

  test "kesepakatan: pemilik + loans.manage bisa, atasan 403, audit + no-store", ctx do
    for user <- [ctx.owner_user, ctx.hr] do
      conn = build_conn() |> log_in_user(user) |> get(~p"/kasbon/#{ctx.loan.id}/kesepakatan")
      assert response(conn, 200) =~ "KESEPAKATAN"
      assert response(conn, 200) =~ "900.000"
      refute response(conn, 200) =~ "Keperluan keluarga"
      assert get_resp_header(conn, "cache-control") == ["private, no-store"]
    end

    conn =
      build_conn()
      |> log_in_user(ctx.supervisor_user)
      |> get(~p"/kasbon/#{ctx.loan.id}/kesepakatan")

    assert response(conn, 403)
    assert Repo.aggregate(AccessLog, :count) == 2
  end

  test "tanda tangan, bukti cair, bukti bayar: atasan selalu 403", ctx do
    paths = [
      ~p"/kasbon/#{ctx.loan.id}/tanda-tangan",
      ~p"/kasbon/#{ctx.loan.id}/bukti-cair",
      ~p"/kasbon/#{ctx.loan.id}/bukti-bayar/#{ctx.repayment.id}"
    ]

    for path <- paths do
      conn = build_conn() |> log_in_user(ctx.owner_user) |> get(path)
      assert response(conn, 200) =~ "%PDF"
      assert get_resp_header(conn, "cache-control") == ["private, no-store"]

      conn = build_conn() |> log_in_user(ctx.supervisor_user) |> get(path)
      assert response(conn, 403)
    end

    assert Repo.aggregate(AccessLog, :count) == 3
    kinds = AccessLog |> Repo.all() |> Enum.map(& &1.kind) |> Enum.sort()
    assert kinds == ["bukti_bayar", "bukti_cair", "tanda_tangan"]
  end

  test "tanpa login ditolak, id tidak ada 404", ctx do
    conn = get(build_conn(), ~p"/kasbon/#{ctx.loan.id}/kesepakatan")
    assert redirected_to(conn) =~ "/users/log-in"

    conn = build_conn() |> log_in_user(ctx.hr) |> get(~p"/kasbon/999999999/kesepakatan")
    assert response(conn, 404)
  end
end

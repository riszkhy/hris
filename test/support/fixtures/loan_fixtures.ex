defmodule Hris.LoanFixtures do
  @moduledoc """
  Test helpers for Hris.Loans (FR-25 Sprint 24). Tanggal uji
  tetap 30 Des 2026, mulai potong periode gajian Jan 2027.
  """

  alias Hris.{Authorization, Loans}

  @today ~D[2026-12-30]

  def today, do: @today

  def employee_with_user!(attrs \\ %{}) do
    user = Hris.AccountsFixtures.user_fixture()
    employee = Hris.EmployeesFixtures.employee_fixture(Map.merge(%{user_id: user.id}, attrs))
    {Authorization.preload_user(user), employee}
  end

  def hr_user, do: Hris.EmployeesFixtures.user_with_role_fixture("hr")
  def finance_user, do: Hris.EmployeesFixtures.user_with_role_fixture("finance")

  def loan_attrs(overrides \\ %{}) do
    Map.merge(
      %{
        "amount" => 900_000,
        "reason" => "Keperluan keluarga (data uji)",
        "tenor_months" => 3,
        "start_period" => "2027-01"
      },
      overrides
    )
  end

  def loan_fixture(user, employee, overrides \\ %{}) do
    {:ok, loan} = Loans.create_loan(user, employee, loan_attrs(overrides), today: @today)
    loan
  end

  @doc "Kasbon disetujui dua orang + kesepakatan aplikasi, siap cair."
  def approved_loan_fixture(user, employee, overrides \\ %{}, approve_attrs \\ %{}) do
    loan = loan_fixture(user, employee, overrides)
    {:ok, loan} = Loans.review_loan(loan, hr_user())
    {:ok, loan} = Loans.approve_loan(loan, finance_user(), approve_attrs)
    {:ok, loan} = Loans.agree_agreement(loan, user)
    loan
  end

  @doc "Kasbon aktif sesudah pencairan manual tercatat."
  def active_loan_fixture(user, employee, overrides \\ %{}, approve_attrs \\ %{}) do
    loan = approved_loan_fixture(user, employee, overrides, approve_attrs)

    {:ok, loan} =
      Loans.disburse_loan(
        loan,
        hr_user(),
        %{"disbursed_on" => "2026-12-30", "disbursement_method" => "transfer"},
        nil
      )

    loan
  end
end

defmodule HrisWeb.SettingLive.Index do
  @moduledoc """
  Setting System Admin (Sprint 10): tab Pengguna (termasuk antrean
  persetujuan registrasi), Peran & Izin (matriks RBAC), Audit.
  Rute di live_session :require_system_admin; mutasi juga diperiksa
  ulang di Hris.Setting.
  """
  use HrisWeb, :live_view

  alias Hris.Accounts
  alias Hris.Accounts.User
  alias Hris.Authorization
  alias Hris.Employees
  alias Hris.Roles
  alias Hris.Setting

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(:page_title, "Setting")
     |> assign(:filter, %{"search" => "", "role_id" => "", "status" => ""})
     |> reload()}
  end

  defp reload(socket) do
    filter = socket.assigns.filter

    socket
    |> assign(
      :users,
      Setting.list_users(
        search: filter["search"],
        role_id: filter["role_id"],
        status: filter["status"]
      )
    )
    |> assign(:pending, Setting.pending_registrations())
    |> assign(:last_logins, Setting.last_logins())
    |> assign(:roles, Roles.list_roles())
    |> assign(:employees, Employees.list_employees())
    |> assign(:audit_logs, Setting.list_audit_logs())
    # Audit unduhan laporan Sprint 11 (FR-09), 100 terakhir.
    |> assign(:export_logs, Hris.Reports.list_export_logs(100))
    # Audit email notifikasi Sprint 12 (FR-10): hitungan tertunda/
    # gagal 30 hari + 20 pengiriman terakhir.
    |> assign(:email_audit, Hris.Notifications.email_delivery_audit(20))
    # Audit akses dokumen karyawan Sprint 13 (FR-11), 100 terakhir.
    |> assign(:document_logs, Hris.Documents.list_access_logs(100))
    |> assign(:cv_logs, Hris.Recruitment.list_access_logs(100))
    |> assign(:permissions, Authorization.permissions())
  end

  defp actor(socket), do: socket.assigns.current_scope.user

  defp done(socket, message) do
    {:noreply, socket |> put_flash(:info, message) |> reload()}
  end

  defp failed(socket, reason) do
    {:noreply, put_flash(socket, :error, error_message(reason))}
  end

  defp error_message(:unauthorized), do: "Hanya System Admin yang bisa melakukan ini."
  defp error_message(:cannot_change_own_role), do: "Role akun sendiri tidak bisa diubah."
  defp error_message(:cannot_change_own_status), do: "Akun sendiri tidak bisa dinonaktifkan."

  defp error_message(:cannot_reset_own_password),
    do: "Reset password sendiri lewat Pengaturan akun."

  defp error_message(:last_system_admin), do: "Minimal satu System Admin aktif harus selalu ada."
  defp error_message(:builtin_role), do: "Role bawaan tidak bisa dihapus."
  defp error_message(:builtin_role_slug_locked), do: "Slug role bawaan tidak bisa diubah."
  defp error_message(:role_in_use), do: "Role masih dipakai pengguna; pindahkan dulu."

  defp error_message(:system_admin_permissions_locked),
    do: "Izin System Admin tidak bisa dikurangi."

  defp error_message(:employee_not_found), do: "Karyawan tidak ditemukan."
  defp error_message(:employee_already_linked), do: "Karyawan sudah terhubung ke akun lain."
  defp error_message(:not_pending), do: "Pendaftaran ini sudah diputuskan."
  defp error_message(:role_required), do: "Role wajib dipilih."
  defp error_message(:role_not_found), do: "Role tidak ditemukan."

  defp error_message(%Ecto.Changeset{} = changeset) do
    changeset
    |> Ecto.Changeset.traverse_errors(fn {msg, opts} ->
      Enum.reduce(opts, msg, fn {key, value}, acc ->
        String.replace(acc, "%{#{key}}", to_string(value))
      end)
    end)
    |> Enum.map_join("; ", fn {field, msgs} -> "#{field}: #{Enum.join(msgs, ", ")}" end)
  end

  defp error_message(other), do: "Gagal: #{inspect(other)}"

  ## Pengguna

  @impl true
  def handle_event("filter", %{"filter" => filter}, socket) do
    {:noreply, socket |> assign(:filter, filter) |> reload()}
  end

  def handle_event("create_user", %{"user" => params}, socket) do
    case Setting.create_user(actor(socket), params) do
      {:ok, user} ->
        done(
          socket,
          "Akun #{user.email} dibuat. Password sementara wajib diganti saat login pertama."
        )

      {:error, reason} ->
        failed(socket, reason)
    end
  end

  def handle_event("change_role", %{"user_id" => id, "role_id" => role_id}, socket) do
    user = Accounts.get_user!(id)

    case Setting.change_user_role(actor(socket), user, role_id) do
      {:ok, updated} -> done(socket, "Role #{updated.email} diubah menjadi #{updated.role.name}.")
      {:error, reason} -> failed(socket, reason)
    end
  end

  def handle_event("set_status", %{"id" => id, "status" => status}, socket) do
    user = Accounts.get_user!(id)

    case Setting.set_user_status(actor(socket), user, status) do
      {:ok, updated, tokens} ->
        HrisWeb.UserAuth.disconnect_sessions(tokens)
        done(socket, "Status #{updated.email}: #{User.status_label(updated.status)}.")

      {:error, reason} ->
        failed(socket, reason)
    end
  end

  def handle_event("reset_password", %{"user_id" => id, "password" => password}, socket) do
    user = Accounts.get_user!(id)

    case Setting.reset_password(actor(socket), user, password) do
      {:ok, updated, tokens} ->
        HrisWeb.UserAuth.disconnect_sessions(tokens)
        done(socket, "Password #{updated.email} di-reset; wajib diganti saat login berikutnya.")

      {:error, reason} ->
        failed(socket, reason)
    end
  end

  def handle_event("link_employee", %{"user_id" => id, "employee_id" => employee_id}, socket) do
    user = Accounts.get_user!(id)

    result =
      if employee_id in [nil, ""] do
        Setting.unlink_employee(actor(socket), user)
      else
        Setting.link_employee(actor(socket), user, employee_id)
      end

    case result do
      {:ok, updated} -> done(socket, "Tautan karyawan #{updated.email} diperbarui.")
      {:error, reason} -> failed(socket, reason)
    end
  end

  def handle_event("approve", %{"user_id" => id} = params, socket) do
    user = Accounts.get_user!(id)

    case Setting.approve_registration(actor(socket), user, params) do
      {:ok, updated} ->
        done(socket, "Pendaftaran #{updated.email} disetujui sebagai #{updated.role.name}.")

      {:error, reason} ->
        failed(socket, reason)
    end
  end

  def handle_event("reject", %{"id" => id}, socket) do
    user = Accounts.get_user!(id)

    case Setting.reject_registration(actor(socket), user) do
      {:ok, updated, tokens} ->
        HrisWeb.UserAuth.disconnect_sessions(tokens)
        done(socket, "Pendaftaran #{updated.email} ditolak.")

      {:error, reason} ->
        failed(socket, reason)
    end
  end

  ## Role & izin

  def handle_event("create_role", %{"role" => params}, socket) do
    case Setting.create_role(actor(socket), params) do
      {:ok, role} -> done(socket, "Role #{role.name} dibuat. Atur izinnya di matriks.")
      {:error, reason} -> failed(socket, reason)
    end
  end

  def handle_event("update_role", %{"role_id" => id, "role" => params}, socket) do
    role = Roles.get_role!(id)

    case Setting.update_role(actor(socket), role, params) do
      {:ok, updated} -> done(socket, "Role #{updated.name} diperbarui.")
      {:error, reason} -> failed(socket, reason)
    end
  end

  def handle_event("delete_role", %{"id" => id}, socket) do
    role = Roles.get_role!(id)

    case Setting.delete_role(actor(socket), role) do
      {:ok, deleted} -> done(socket, "Role #{deleted.name} dihapus.")
      {:error, reason} -> failed(socket, reason)
    end
  end

  def handle_event("save_permissions", %{"role_id" => id} = params, socket) do
    role = Roles.get_role!(id)
    keys = Map.get(params, "permissions", [])

    case Setting.set_role_permissions(actor(socket), role, keys) do
      {:ok, updated} -> done(socket, "Izin role #{updated.name} disimpan.")
      {:error, reason} -> failed(socket, reason)
    end
  end

  ## Render

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} current_path="/setting">
      <div class="setting-page">
        <header class="pb-4">
          <h1 class="text-3xl font-bold leading-9 text-primary">Setting</h1>
          <p class="mt-1 text-sm text-base-content/70">
            Khusus System Admin: pengguna, role & izin, audit.
          </p>
        </header>

        <div class="tabs tabs-boxed mt-1 text-sm font-medium" role="tablist">
          <.link
            navigate={~p"/setting/pengguna"}
            id="tab-pengguna"
            class={["tab min-h-11", @live_action == :pengguna && "tab-active"]}
          >
            Pengguna
            <span :if={@pending != []} class="badge badge-warning badge-sm ms-1">{length(@pending)}</span>
          </.link>
          <.link
            navigate={~p"/setting/peran"}
            id="tab-peran"
            class={["tab min-h-11", @live_action == :peran && "tab-active"]}
          >
            Peran & Izin
          </.link>
          <.link
            navigate={~p"/setting/audit"}
            id="tab-audit"
            class={["tab min-h-11", @live_action == :audit && "tab-active"]}
          >
            Audit
          </.link>
        </div>

        <%= case @live_action do %>
          <% :pengguna -> %>
            <.pengguna_tab {assigns} />
          <% :peran -> %>
            <.peran_tab {assigns} />
          <% :audit -> %>
            <.audit_tab {assigns} />
        <% end %>
      </div>
    </Layouts.app>
    """
  end

  defp pengguna_tab(assigns) do
    ~H"""
    <section :if={@pending != []} id="pending-registrations" class="mt-4">
      <h2 class="text-lg font-semibold leading-7">
        Antrean persetujuan registrasi ({length(@pending)})
      </h2>

      <%!-- HP: kartu per pendaftar, form full-width (poles mobile 16 Des 2026) --%>
      <div class="mt-3 space-y-3 md:hidden">
        <article
          :for={user <- @pending}
          id={"pending-mobile-#{user.id}"}
          class="rounded-box p-4 ring-1 ring-base-300"
        >
          <p class="font-semibold break-all">{user.email}</p>
          <p class="text-xs leading-5 text-base-content/60">
            Daftar {Calendar.strftime(user.inserted_at, "%d/%m/%Y %H:%M")}
          </p>
          <.approve_form user={user} roles={@roles} employees={@employees} suffix="-mobile" />
        </article>
      </div>

      <div class="hidden overflow-x-auto md:block">
        <table class="table">
          <thead>
            <tr>
              <th class="text-xs font-semibold uppercase tracking-wide text-base-content/60">
                Email
              </th><th class="text-xs font-semibold uppercase tracking-wide text-base-content/60">
                Daftar
              </th><th class="text-xs font-semibold uppercase tracking-wide text-base-content/60">
                Role
              </th><th class="text-xs font-semibold uppercase tracking-wide text-base-content/60">
                Karyawan
              </th><th class="text-xs font-semibold uppercase tracking-wide text-base-content/60">
              </th>
            </tr>
          </thead>
          <tbody>
            <tr :for={user <- @pending} class="align-top" id={"pending-#{user.id}"}>
              <td>{user.email}</td>
              <td class="whitespace-nowrap">
                {Calendar.strftime(user.inserted_at, "%d/%m/%Y %H:%M")}
              </td>
              <td colspan="3">
                <.approve_form user={user} roles={@roles} employees={@employees} suffix="" />
              </td>
            </tr>
          </tbody>
        </table>
      </div>
    </section>

    <section class="mt-6">
      <h2 class="text-lg font-semibold leading-7">Buat akun</h2>
      <.form
        for={%{}}
        as={:user}
        id="create-user-form"
        phx-submit="create_user"
        class="mt-2 grid gap-2 sm:flex sm:flex-wrap sm:items-end"
      >
        <div class="w-full sm:w-auto">
          <.input name="user[email]" value="" type="email" label="Email" required />
        </div>
        <div class="w-full sm:w-auto">
          <.input name="user[password]" value="" type="password" label="Password sementara" required />
        </div>
        <div class="w-full sm:w-auto">
          <.input
            name="user[role_id]"
            value=""
            type="select"
            label="Role"
            options={role_options(@roles)}
          />
        </div>
        <div class="w-full sm:w-auto">
          <.input
            name="user[employee_id]"
            type="select"
            label="Karyawan (opsional)"
            value=""
            options={employee_options(@employees)}
          />
        </div>
        <.button variant="primary" class="btn btn-primary min-h-11 w-full sm:w-auto">
          Buat akun
        </.button>
      </.form>
      <p class="mt-1 text-xs leading-5 text-base-content/60">
        Password sementara wajib diganti pengguna saat login pertama.
      </p>
    </section>

    <section class="mt-6">
      <h2 class="text-lg font-semibold leading-7">Semua pengguna</h2>
      <.form
        for={%{}}
        as={:filter}
        id="user-filter-form"
        phx-change="filter"
        class="mt-2 grid gap-2 sm:flex sm:flex-wrap sm:items-end"
      >
        <div class="w-full sm:w-auto">
          <.input name="filter[search]" value={@filter["search"]} label="Cari email" />
        </div>
        <div class="w-full sm:w-auto">
          <.input
            name="filter[role_id]"
            type="select"
            label="Role"
            value={@filter["role_id"]}
            options={[{"Semua role", ""} | role_options(@roles)]}
          />
        </div>
        <div class="w-full sm:w-auto">
          <.input
            name="filter[status]"
            type="select"
            label="Status"
            value={@filter["status"]}
            options={[{"Semua status", ""} | Enum.map(User.statuses(), &{User.status_label(&1), &1})]}
          />
        </div>
      </.form>

      <%!-- HP: kartu per pengguna, form aksi bertumpuk full-width --%>
      <div class="mt-3 space-y-3 md:hidden">
        <article
          :for={user <- @users}
          id={"user-mobile-#{user.id}"}
          class="rounded-box p-4 ring-1 ring-base-300"
        >
          <p class="font-semibold break-all">{user.email}</p>
          <p class="mt-1 flex flex-wrap gap-1">
            <span class="badge badge-outline h-auto min-h-6 whitespace-nowrap px-2.5 py-1 text-xs font-medium">{user.role.name}</span>
            <span class="badge badge-ghost h-auto min-h-6 whitespace-nowrap px-2.5 py-1 text-xs font-medium">{User.status_label(
              user.status
            )}</span>
            <span
              :if={user.must_change_password}
              class="badge badge-warning h-auto min-h-6 whitespace-nowrap px-2.5 py-1 text-xs font-medium"
            >
              wajib ganti password
            </span>
            <span
              :if={!user.confirmed_at}
              class="badge badge-ghost h-auto min-h-6 whitespace-nowrap px-2.5 py-1 text-xs font-medium"
            >
              belum terkonfirmasi
            </span>
          </p>
          <dl class="mt-2 space-y-1 text-sm">
            <div class="flex gap-2">
              <dt class="text-base-content/60">Karyawan</dt>
              <dd>{user.employee_name || "-"}</dd>
            </div>
            <div class="flex gap-2">
              <dt class="text-base-content/60">Dibuat</dt>
              <dd>{Calendar.strftime(user.inserted_at, "%d/%m/%Y")}</dd>
            </div>
            <div class="flex gap-2">
              <dt class="text-base-content/60">Login terakhir</dt>
              <dd>
                {if @last_logins[user.id],
                  do: Calendar.strftime(@last_logins[user.id], "%d/%m/%Y %H:%M"),
                  else: "belum pernah"}
              </dd>
            </div>
          </dl>
          <div class="mt-3 border-t border-base-300 pt-3">
            <.user_actions
              user={user}
              roles={@roles}
              employees={@employees}
              current_user_id={@current_scope.user.id}
              suffix="-mobile"
            />
          </div>
        </article>
        <p :if={@users == []} class="text-xs leading-5 text-base-content/60">
          Tidak ada pengguna yang cocok dengan filter.
        </p>
      </div>

      <div class="hidden overflow-x-auto md:block">
        <table class="table" id="users-table">
          <thead>
            <tr>
              <th class="min-w-[13rem] max-w-[13rem] text-xs font-semibold uppercase tracking-wide text-base-content/60">
                Email
              </th><th class="text-xs font-semibold uppercase tracking-wide text-base-content/60">
                Role
              </th><th class="text-xs font-semibold uppercase tracking-wide text-base-content/60">
                Status
              </th><th class="text-xs font-semibold uppercase tracking-wide text-base-content/60">
                Karyawan
              </th><th class="text-xs font-semibold uppercase tracking-wide text-base-content/60">
                Aktivitas
              </th><th class="text-xs font-semibold uppercase tracking-wide text-base-content/60">
                Aksi
              </th>
            </tr>
          </thead>
          <tbody>
            <tr :for={user <- @users} class="align-top" id={"user-#{user.id}"}>
              <td class="min-w-[13rem] max-w-[13rem] break-all">
                {user.email}
                <span
                  :if={user.must_change_password}
                  class="badge badge-warning h-auto min-h-6 whitespace-nowrap px-2.5 py-1 text-xs font-medium"
                >wajib ganti password</span>
                <span
                  :if={!user.confirmed_at}
                  class="badge badge-ghost h-auto min-h-6 whitespace-nowrap px-2.5 py-1 text-xs font-medium"
                >belum terkonfirmasi</span>
              </td>
              <td>
                <span class="badge badge-outline h-auto min-h-6 whitespace-nowrap px-2.5 py-1 text-xs font-medium">{user.role.name}</span>
              </td>
              <td>
                <span class="badge badge-ghost h-auto min-h-6 whitespace-nowrap px-2.5 py-1 text-xs font-medium">{User.status_label(
                  user.status
                )}</span>
              </td>
              <td class="max-w-[8rem] break-words">{user.employee_name || "-"}</td>
              <td class="whitespace-nowrap text-xs leading-5">
                <span class="text-base-content/60">Dibuat</span>
                {Calendar.strftime(user.inserted_at, "%d/%m/%Y")}<br />
                <span class="text-base-content/60">Login</span>
                {if @last_logins[user.id],
                  do: Calendar.strftime(@last_logins[user.id], "%d/%m/%Y %H:%M"),
                  else: "belum pernah"}
              </td>
              <td class="w-[20rem] min-w-[20rem]">
                <.user_actions
                  user={user}
                  roles={@roles}
                  employees={@employees}
                  current_user_id={@current_scope.user.id}
                  suffix=""
                />
              </td>
            </tr>
          </tbody>
        </table>
      </div>
    </section>
    """
  end

  # Form persetujuan registrasi; suffix membedakan ID versi kartu HP
  # ("-mobile") dari tabel desktop ("") agar tidak ada ID duplikat.
  attr :user, :map, required: true
  attr :roles, :list, required: true
  attr :employees, :list, required: true
  attr :suffix, :string, default: ""

  defp approve_form(assigns) do
    ~H"""
    <.form
      for={%{}}
      as={:approve}
      id={"approve-form-#{@user.id}#{@suffix}"}
      phx-submit="approve"
      class="mt-3 flex flex-col gap-2 md:mt-0 md:flex-row md:flex-wrap md:items-end"
    >
      <input type="hidden" name="user_id" value={@user.id} />
      <div class="w-full md:w-auto">
        <.input
          name="role_id"
          type="select"
          label="Role"
          value={@user.role_id}
          options={role_options(@roles)}
        />
      </div>
      <div class="w-full md:w-auto">
        <.input
          name="employee_id"
          type="select"
          label="Karyawan (opsional)"
          value=""
          options={employee_options(@employees)}
        />
      </div>
      <.button variant="primary" class="btn btn-primary min-h-11 w-full md:w-auto">
        Setujui
      </.button>
      <button
        type="button"
        class="btn btn-error btn-outline min-h-11 w-full md:w-auto"
        phx-click="reject"
        phx-value-id={@user.id}
        data-confirm="Tolak pendaftaran ini?"
      >
        Tolak
      </button>
    </.form>
    """
  end

  # Form aksi per pengguna (ganti role, tautkan karyawan, reset
  # password, aktif/nonaktif); bertumpuk full-width di HP.
  attr :user, :map, required: true
  attr :roles, :list, required: true
  attr :employees, :list, required: true
  attr :current_user_id, :integer, required: true
  attr :suffix, :string, default: ""

  defp user_actions(assigns) do
    ~H"""
    <div class={["flex flex-col gap-3", @suffix == "" && "md:gap-2"]}>
      <.form
        for={%{}}
        as={:role_change}
        id={"role-form-#{@user.id}#{@suffix}"}
        phx-submit="change_role"
        class={["flex flex-col gap-1", @suffix == "" && "md:flex-row md:items-end"]}
      >
        <input type="hidden" name="user_id" value={@user.id} />
        <div class={["w-full", @suffix == "" && "md:min-w-0 md:flex-1"]}>
          <.input
            name="role_id"
            type="select"
            label="Role"
            value={@user.role_id}
            options={role_options(@roles)}
            class={@suffix == "" && "select select-sm w-full"}
            disabled={@user.id == @current_user_id}
          />
        </div>
        <.button
          class={[
            "btn btn-primary btn-soft min-h-11 w-full",
            @suffix == "" && "btn-sm shrink-0 md:min-h-9 md:w-auto"
          ]}
          disabled={@user.id == @current_user_id}
        >
          Simpan
        </.button>
      </.form>
      <.form
        for={%{}}
        as={:link}
        id={"link-form-#{@user.id}#{@suffix}"}
        phx-submit="link_employee"
        class={["flex flex-col gap-1", @suffix == "" && "md:flex-row md:items-end"]}
      >
        <input type="hidden" name="user_id" value={@user.id} />
        <div class={["w-full", @suffix == "" && "md:min-w-0 md:flex-1"]}>
          <.input
            name="employee_id"
            type="select"
            label="Karyawan"
            value={linked_employee_id(@employees, @user)}
            options={employee_options(@employees)}
            class={@suffix == "" && "select select-sm w-full"}
          />
        </div>
        <.button class={[
          "btn btn-primary btn-soft min-h-11 w-full",
          @suffix == "" && "btn-sm shrink-0 md:min-h-9 md:w-auto"
        ]}>Tautkan</.button>
      </.form>
      <.form
        for={%{}}
        as={:reset}
        id={"reset-form-#{@user.id}#{@suffix}"}
        phx-submit="reset_password"
        class={["flex flex-col gap-1", @suffix == "" && "md:flex-row md:items-end"]}
      >
        <input type="hidden" name="user_id" value={@user.id} />
        <div class={["w-full", @suffix == "" && "md:min-w-0 md:flex-1"]}>
          <.input
            name="password"
            value=""
            type="password"
            label="Password sementara baru"
            class={@suffix == "" && "input input-sm w-full"}
          />
        </div>
        <.button
          class={[
            "btn btn-primary btn-soft min-h-11 w-full",
            @suffix == "" && "btn-sm shrink-0 md:min-h-9 md:w-auto"
          ]}
          disabled={@user.id == @current_user_id}
        >
          Reset
        </.button>
      </.form>
      <.button
        :if={@user.status == "aktif"}
        class={[
          "btn btn-error btn-outline min-h-11 w-full",
          @suffix == "" && "btn-sm md:min-h-9 md:w-auto md:self-start"
        ]}
        phx-click="set_status"
        phx-value-id={@user.id}
        phx-value-status="nonaktif"
        disabled={@user.id == @current_user_id}
        data-confirm="Nonaktifkan akun ini? Sesi aktifnya diputus."
      >
        Nonaktifkan
      </.button>
      <.button
        :if={@user.status == "nonaktif"}
        class={[
          "btn btn-success btn-outline min-h-11 w-full",
          @suffix == "" && "btn-sm md:min-h-9 md:w-auto md:self-start"
        ]}
        phx-click="set_status"
        phx-value-id={@user.id}
        phx-value-status="aktif"
      >
        Aktifkan
      </.button>
    </div>
    """
  end

  # Sprint 22 §3.4: tandai role pemegang kombinasi berbahaya
  # (payroll.manage/salary_config.manage + payroll.approve).
  # System Admin dikecualikan (selalu semua izin; maker-checker
  # tetap melarang menyetujui run sendiri).
  defp dangerous_payroll_combo?(%{slug: "system_admin"}), do: false

  defp dangerous_payroll_combo?(role) do
    keys = Enum.map(role.permissions, & &1.permission)

    "payroll.approve" in keys and
      ("payroll.manage" in keys or "salary_config.manage" in keys)
  end

  defp peran_tab(assigns) do
    ~H"""
    <section class="mt-4">
      <p id="payroll-approve-note" class="text-sm opacity-70">
        Pemisahan tugas payroll: payroll.approve (pemeriksa) sebaiknya
        tidak satu role dengan payroll.manage/salary_config.manage
        (maker). Pemeriksa tanpa payroll.view hanya melihat snapshot
        total + perbandingan, bukan rincian slip — pasangkan
        payroll.view bila Finance perlu rincian. Role contoh Finance
        (dashboard.view, payroll.view, payroll.approve) dibuat migrasi
        tanpa pengguna; pasang orangnya lewat tab Pengguna.
      </p>
      <h2 class="mt-3 text-lg font-semibold leading-7">Buat role custom</h2>
      <.form
        for={%{}}
        as={:role}
        id="create-role-form"
        phx-submit="create_role"
        class="mt-2 flex flex-wrap items-end gap-2"
      >
        <.input name="role[name]" value="" label="Nama role" required />
        <.input name="role[slug]" value="" label="Slug (huruf kecil_garis_bawah)" required />
        <.button variant="primary" class="min-h-11">Buat role</.button>
      </.form>
    </section>

    <section
      :for={role <- @roles}
      id={"role-#{role.id}"}
      class="mt-6 rounded-box ring-1 ring-base-300 p-4"
    >
      <div class="flex flex-wrap items-center gap-2">
        <h3 class="text-base font-semibold">{role.name}</h3>
        <span class="badge badge-outline h-auto min-h-6 whitespace-nowrap px-2.5 py-1 text-xs font-medium">{role.slug}</span>
        <span
          :if={role.builtin}
          class="badge badge-neutral h-auto min-h-6 whitespace-nowrap px-2.5 py-1 text-xs font-medium"
        >bawaan</span>
        <span
          :if={dangerous_payroll_combo?(role)}
          id={"dangerous-payroll-combo-#{role.id}"}
          class="badge badge-error h-auto min-h-6 whitespace-nowrap px-2.5 py-1 text-xs font-medium"
        >
          Kombinasi berbahaya: pembuat + pemeriksa payroll satu role
        </span>
        <.button
          :if={!role.builtin}
          class="btn btn-error btn-outline btn-sm ms-auto min-h-11"
          phx-click="delete_role"
          phx-value-id={role.id}
          data-confirm="Hapus role ini?"
        >
          Hapus role
        </.button>
      </div>

      <.form
        for={%{}}
        as={:role}
        id={"edit-role-form-#{role.id}"}
        phx-submit="update_role"
        class="mt-3 flex flex-wrap items-end gap-2"
      >
        <input type="hidden" name="role_id" value={role.id} />
        <.input name="role[name]" value={role.name} label="Nama role" required />
        <.input
          name="role[slug]"
          value={role.slug}
          label="Slug"
          required
          disabled={role.builtin}
        />
        <.button class="min-h-11">Simpan nama role</.button>
        <span :if={role.builtin} class="text-xs leading-5 text-base-content/60">
          Slug role bawaan terkunci.
        </span>
      </.form>

      <.form
        for={%{}}
        as={:permissions}
        id={"permissions-form-#{role.id}"}
        phx-submit="save_permissions"
        class="mt-3"
      >
        <input type="hidden" name="role_id" value={role.id} />
        <div class="grid gap-2 sm:grid-cols-2 lg:grid-cols-3">
          <label
            :for={{key, label, group} <- @permissions}
            class="flex min-h-11 items-center gap-2 rounded-lg px-2 hover:bg-base-200"
          >
            <input
              type="checkbox"
              name="permissions[]"
              value={key}
              checked={
                role.slug == "system_admin" or key in Enum.map(role.permissions, & &1.permission)
              }
              disabled={role.slug == "system_admin"}
              class="checkbox checkbox-primary"
            />
            <span class="text-sm"><span class="text-base-content/50">{group}:</span> {label}</span>
          </label>
        </div>
        <.button :if={role.slug != "system_admin"} variant="primary" class="mt-3 min-h-11">
          Simpan izin {role.name}
        </.button>
        <p :if={role.slug == "system_admin"} class="mt-2 text-xs leading-5 text-base-content/60">
          System Admin selalu punya semua izin + Setting; tidak bisa dikurangi.
        </p>
      </.form>
    </section>
    """
  end

  defp audit_tab(assigns) do
    ~H"""
    <section class="mt-4">
      <h2 class="text-lg font-semibold leading-7">Audit perubahan Setting</h2>

      <%!-- HP: kartu ringkas per catatan audit --%>
      <div class="mt-3 space-y-3 md:hidden">
        <article
          :for={log <- @audit_logs}
          id={"audit-mobile-#{log.id}"}
          class="rounded-box p-4 ring-1 ring-base-300"
        >
          <p class="flex flex-wrap items-center gap-2">
            <span class="badge badge-outline h-auto min-h-6 whitespace-nowrap px-2.5 py-1 text-xs font-medium">{log.action}</span>
            <span class="text-xs leading-5 text-base-content/60">
              {Calendar.strftime(log.inserted_at, "%d/%m/%Y %H:%M")}
            </span>
          </p>
          <dl class="mt-2 space-y-1 text-sm">
            <div class="flex gap-2">
              <dt class="text-base-content/60">Pelaku</dt>
              <dd class="break-all">{log.actor && log.actor.email}</dd>
            </div>
            <div class="flex gap-2">
              <dt class="text-base-content/60">Target</dt>
              <dd class="break-all">{log.target}</dd>
            </div>
            <div class="flex gap-2">
              <dt class="text-base-content/60">Detail</dt>
              <dd class="break-words text-xs">{format_detail(log.detail)}</dd>
            </div>
          </dl>
        </article>
      </div>

      <div class="hidden overflow-x-auto md:block">
        <table class="table" id="audit-table">
          <thead>
            <tr>
              <th class="text-xs font-semibold uppercase tracking-wide text-base-content/60">
                Waktu
              </th><th class="text-xs font-semibold uppercase tracking-wide text-base-content/60">
                Pelaku
              </th><th class="text-xs font-semibold uppercase tracking-wide text-base-content/60">
                Aksi
              </th><th class="text-xs font-semibold uppercase tracking-wide text-base-content/60">
                Target
              </th><th class="text-xs font-semibold uppercase tracking-wide text-base-content/60">
                Detail
              </th>
            </tr>
          </thead>
          <tbody>
            <tr :for={log <- @audit_logs} class="align-top" id={"audit-#{log.id}"}>
              <td class="whitespace-nowrap">
                {Calendar.strftime(log.inserted_at, "%d/%m/%Y %H:%M")}
              </td>
              <td>{log.actor && log.actor.email}</td>
              <td>{log.action}</td>
              <td>{log.target}</td>
              <td class="max-w-xs break-words text-xs">{format_detail(log.detail)}</td>
            </tr>
          </tbody>
        </table>
      </div>
      <p :if={@audit_logs == []} class="mt-2 text-xs leading-5 text-base-content/60">
        Belum ada perubahan Setting tercatat.
      </p>

      <h2 class="mt-8 text-lg font-semibold leading-7">Unduhan Laporan</h2>
      <p class="mt-1 text-xs leading-5 text-base-content/60">
        Setiap berkas laporan yang diunduh tercatat: pelaku, laporan,
        format, filter, jumlah baris, dan waktu (WIB).
      </p>

      <%!-- HP: kartu ringkas per unduhan laporan --%>
      <div class="mt-3 space-y-3 md:hidden">
        <article
          :for={log <- @export_logs}
          id={"export-log-mobile-#{log.id}"}
          class="rounded-box p-4 ring-1 ring-base-300"
        >
          <p class="flex flex-wrap items-center gap-2">
            <span class="badge badge-outline h-auto min-h-6 whitespace-nowrap px-2.5 py-1 text-xs font-medium">
              {export_report_label(log.report)} · {String.upcase(log.format)}
            </span>
            <span class="text-xs leading-5 text-base-content/60">
              {Hris.Attendance.format_jakarta_datetime(log.inserted_at)} WIB
            </span>
          </p>
          <dl class="mt-2 space-y-1 text-sm">
            <div class="flex gap-2">
              <dt class="text-base-content/60">Pelaku</dt>
              <dd class="break-all">{export_actor_email(log)}</dd>
            </div>
            <div class="flex gap-2">
              <dt class="text-base-content/60">Filter</dt>
              <dd class="break-words text-xs">{format_export_filters(log.filters)}</dd>
            </div>
            <div class="flex gap-2">
              <dt class="text-base-content/60">Baris</dt>
              <dd>{log.row_count}</dd>
            </div>
            <div class="flex gap-2">
              <dt class="text-base-content/60">Berkas</dt>
              <dd class="break-all text-xs">{log.file_name}</dd>
            </div>
          </dl>
        </article>
      </div>

      <div class="hidden overflow-x-auto md:block">
        <table class="table" id="export-logs-table">
          <thead>
            <tr>
              <th class="text-xs font-semibold uppercase tracking-wide text-base-content/60">
                Waktu (WIB)
              </th><th class="text-xs font-semibold uppercase tracking-wide text-base-content/60">
                Pelaku
              </th><th class="text-xs font-semibold uppercase tracking-wide text-base-content/60">
                Laporan
              </th><th class="text-xs font-semibold uppercase tracking-wide text-base-content/60">
                Format
              </th><th class="text-xs font-semibold uppercase tracking-wide text-base-content/60">
                Filter
              </th><th class="text-xs font-semibold uppercase tracking-wide text-base-content/60">
                Baris
              </th><th class="text-xs font-semibold uppercase tracking-wide text-base-content/60">
                Berkas
              </th>
            </tr>
          </thead>
          <tbody>
            <tr :for={log <- @export_logs} class="align-top" id={"export-log-#{log.id}"}>
              <td class="whitespace-nowrap">
                {Hris.Attendance.format_jakarta_datetime(log.inserted_at)}
              </td>
              <td>{export_actor_email(log)}</td>
              <td>{export_report_label(log.report)}</td>
              <td>{String.upcase(log.format)}</td>
              <td class="max-w-xs break-words text-xs">{format_export_filters(log.filters)}</td>
              <td>{log.row_count}</td>
              <td class="max-w-xs break-all text-xs">{log.file_name}</td>
            </tr>
          </tbody>
        </table>
      </div>
      <p
        :if={@export_logs == []}
        id="export-logs-empty"
        class="mt-2 text-xs leading-5 text-base-content/60"
      >
        Belum ada unduhan laporan tercatat.
      </p>

      <h2 class="mt-8 text-lg font-semibold leading-7">Email notifikasi</h2>
      <p class="mt-1 text-xs leading-5 text-base-content/60">
        Pengiriman email notifikasi (FR-10): 30 hari terakhir
        <span id="email-audit-counts">
          {@email_audit.tertunda_prasyarat_30d} tertunda karena mailer belum aktif, {@email_audit.gagal_30d} gagal.
        </span>
        Email tidak pernah diklaim terkirim selama mailer belum terkonfigurasi.
      </p>

      <%!-- HP: kartu ringkas per pengiriman email --%>
      <div class="mt-3 space-y-3 md:hidden">
        <article
          :for={delivery <- @email_audit.recent}
          id={"email-delivery-mobile-#{delivery.id}"}
          class="rounded-box p-4 ring-1 ring-base-300"
        >
          <p class="flex flex-wrap items-center gap-2">
            <span class="badge badge-outline h-auto min-h-6 whitespace-nowrap px-2.5 py-1 text-xs font-medium">
              {Hris.Notifications.Delivery.status_label(delivery.status)}
            </span>
            <span class="text-xs leading-5 text-base-content/60">
              {Hris.Attendance.format_jakarta_datetime(delivery.inserted_at)} WIB
            </span>
          </p>
          <dl class="mt-2 space-y-1 text-sm">
            <div class="flex gap-2">
              <dt class="text-base-content/60">Penerima</dt>
              <dd class="break-all">{delivery.recipient_user && delivery.recipient_user.email}</dd>
            </div>
            <div class="flex gap-2">
              <dt class="text-base-content/60">Subjek</dt>
              <dd class="break-words">
                {delivery.notification && "[HRIS] " <> delivery.notification.title}
              </dd>
            </div>
            <div :if={delivery.last_error} class="flex gap-2">
              <dt class="text-base-content/60">Galat</dt>
              <dd class="break-words text-xs">{delivery.last_error}</dd>
            </div>
          </dl>
        </article>
      </div>

      <div class="hidden overflow-x-auto md:block">
        <table class="table" id="email-deliveries-table">
          <thead>
            <tr>
              <th class="text-xs font-semibold uppercase tracking-wide text-base-content/60">
                Waktu (WIB)
              </th><th class="text-xs font-semibold uppercase tracking-wide text-base-content/60">
                Penerima
              </th><th class="text-xs font-semibold uppercase tracking-wide text-base-content/60">
                Subjek
              </th><th class="text-xs font-semibold uppercase tracking-wide text-base-content/60">
                Status
              </th><th class="text-xs font-semibold uppercase tracking-wide text-base-content/60">
                Galat
              </th>
            </tr>
          </thead>
          <tbody>
            <tr
              :for={delivery <- @email_audit.recent}
              class="align-top"
              id={"email-delivery-#{delivery.id}"}
            >
              <td class="whitespace-nowrap">
                {Hris.Attendance.format_jakarta_datetime(delivery.inserted_at)}
              </td>
              <td class="break-all">
                {delivery.recipient_user && delivery.recipient_user.email}
              </td>
              <td class="max-w-xs break-words">
                {delivery.notification && "[HRIS] " <> delivery.notification.title}
              </td>
              <td>{Hris.Notifications.Delivery.status_label(delivery.status)}</td>
              <td class="max-w-xs break-words text-xs">{delivery.last_error || "-"}</td>
            </tr>
          </tbody>
        </table>
      </div>
      <p
        :if={@email_audit.recent == []}
        id="email-deliveries-empty"
        class="mt-2 text-xs leading-5 text-base-content/60"
      >
        Belum ada pengiriman email notifikasi tercatat.
      </p>

      <h2 class="mt-8 text-lg font-semibold leading-7">Akses Dokumen</h2>
      <p class="mt-1 text-xs leading-5 text-base-content/60">
        Setiap lihat/unduh/upload/ganti/hapus dokumen karyawan tercatat
        sebelum berkas dikirim: waktu, pelaku, aksi, karyawan, jenis.
        Tanpa isi berkas dan tanpa nama berkas asli.
      </p>

      <%!-- HP: kartu ringkas per akses dokumen --%>
      <div class="mt-3 space-y-3 md:hidden">
        <article
          :for={log <- @document_logs}
          id={"document-log-mobile-#{log.id}"}
          class="rounded-box p-4 ring-1 ring-base-300"
        >
          <p class="flex flex-wrap items-center gap-2">
            <span class="badge badge-outline h-auto min-h-6 whitespace-nowrap px-2.5 py-1 text-xs font-medium">
              {Hris.Documents.AccessLog.action_label(log.action)} · {Hris.Documents.kind_label(
                log.kind
              )}
            </span>
            <span class="text-xs leading-5 text-base-content/60">
              {Hris.Attendance.format_jakarta_datetime(log.inserted_at)} WIB
            </span>
          </p>
          <dl class="mt-2 space-y-1 text-sm">
            <div class="flex gap-2">
              <dt class="text-base-content/60">Pelaku</dt>
              <dd class="break-all">{export_actor_email(log)}</dd>
            </div>
            <div class="flex gap-2">
              <dt class="text-base-content/60">Karyawan</dt>
              <dd>{log.employee_name} ({log.employee_code})</dd>
            </div>
            <div :if={log.reason} class="flex gap-2">
              <dt class="text-base-content/60">Alasan</dt>
              <dd class="break-words">{log.reason}</dd>
            </div>
          </dl>
        </article>
      </div>

      <div class="hidden overflow-x-auto md:block">
        <table class="table" id="document-logs-table">
          <thead>
            <tr>
              <th class="text-xs font-semibold uppercase tracking-wide text-base-content/60">
                Waktu (WIB)
              </th><th class="text-xs font-semibold uppercase tracking-wide text-base-content/60">
                Pelaku
              </th><th class="text-xs font-semibold uppercase tracking-wide text-base-content/60">
                Aksi
              </th><th class="text-xs font-semibold uppercase tracking-wide text-base-content/60">
                Karyawan
              </th><th class="text-xs font-semibold uppercase tracking-wide text-base-content/60">
                Jenis
              </th><th class="text-xs font-semibold uppercase tracking-wide text-base-content/60">
                Alasan
              </th>
            </tr>
          </thead>
          <tbody>
            <tr :for={log <- @document_logs} class="align-top" id={"document-log-#{log.id}"}>
              <td class="whitespace-nowrap">
                {Hris.Attendance.format_jakarta_datetime(log.inserted_at)}
              </td>
              <td class="break-all">{export_actor_email(log)}</td>
              <td>{Hris.Documents.AccessLog.action_label(log.action)}</td>
              <td>{log.employee_name} ({log.employee_code})</td>
              <td>{Hris.Documents.kind_label(log.kind)}</td>
              <td class="max-w-xs break-words text-xs">{log.reason || "-"}</td>
            </tr>
          </tbody>
        </table>
      </div>
      <p
        :if={@document_logs == []}
        id="document-logs-empty"
        class="mt-2 text-xs leading-5 text-base-content/60"
      >
        Belum ada akses dokumen tercatat.
      </p>

      <h2 class="mt-8 text-lg font-semibold leading-7">Akses CV Pelamar</h2>
      <p class="mt-1 text-xs leading-5 text-base-content/60">
        Setiap lihat/unduh CV pelamar dan hapus data pelamar tercatat
        sebelum berkas dikirim: waktu, pelaku, aksi, pelamar, lowongan.
        Tanpa isi berkas.
      </p>

      <div class="mt-3 space-y-3 md:hidden">
        <article
          :for={log <- @cv_logs}
          id={"cv-log-mobile-#{log.id}"}
          class="rounded-box p-4 ring-1 ring-base-300"
        >
          <p class="flex flex-wrap items-center gap-2">
            <span class="badge badge-outline h-auto min-h-6 whitespace-nowrap px-2.5 py-1 text-xs font-medium">
              {Hris.Recruitment.AccessLog.action_label(log.action)}
            </span>
            <span class="text-xs leading-5 text-base-content/60">
              {Hris.Attendance.format_jakarta_datetime(log.inserted_at)} WIB
            </span>
          </p>
          <dl class="mt-2 space-y-1 text-sm">
            <div class="flex gap-2">
              <dt class="text-base-content/60">Pelaku</dt>
              <dd class="break-all">{export_actor_email(log)}</dd>
            </div>
            <div class="flex gap-2">
              <dt class="text-base-content/60">Pelamar</dt>
              <dd>{log.applicant_name}</dd>
            </div>
            <div class="flex gap-2">
              <dt class="text-base-content/60">Lowongan</dt>
              <dd>{log.job_title || "-"}</dd>
            </div>
            <div :if={log.reason} class="flex gap-2">
              <dt class="text-base-content/60">Alasan</dt>
              <dd class="break-words">{log.reason}</dd>
            </div>
          </dl>
        </article>
      </div>

      <div class="hidden overflow-x-auto md:block">
        <table class="table" id="cv-logs-table">
          <thead>
            <tr>
              <th class="text-xs font-semibold uppercase tracking-wide text-base-content/60">
                Waktu (WIB)
              </th><th class="text-xs font-semibold uppercase tracking-wide text-base-content/60">
                Pelaku
              </th><th class="text-xs font-semibold uppercase tracking-wide text-base-content/60">
                Aksi
              </th><th class="text-xs font-semibold uppercase tracking-wide text-base-content/60">
                Pelamar
              </th><th class="text-xs font-semibold uppercase tracking-wide text-base-content/60">
                Lowongan
              </th><th class="text-xs font-semibold uppercase tracking-wide text-base-content/60">
                Alasan
              </th>
            </tr>
          </thead>
          <tbody>
            <tr :for={log <- @cv_logs} class="align-top" id={"cv-log-#{log.id}"}>
              <td class="whitespace-nowrap">
                {Hris.Attendance.format_jakarta_datetime(log.inserted_at)}
              </td>
              <td class="break-all">{export_actor_email(log)}</td>
              <td>{Hris.Recruitment.AccessLog.action_label(log.action)}</td>
              <td>{log.applicant_name}</td>
              <td>{log.job_title || "-"}</td>
              <td class="max-w-xs break-words text-xs">{log.reason || "-"}</td>
            </tr>
          </tbody>
        </table>
      </div>
      <p
        :if={@cv_logs == []}
        id="cv-logs-empty"
        class="mt-2 text-xs leading-5 text-base-content/60"
      >
        Belum ada akses CV pelamar tercatat.
      </p>
    </section>
    """
  end

  defp export_actor_email(%{actor: %{email: email}}), do: email
  defp export_actor_email(_log), do: "-"

  defp export_report_label("absensi"), do: "Absensi"
  defp export_report_label("lembur"), do: "Lembur (pengajuan)"
  defp export_report_label("lembur_ringkasan"), do: "Lembur (ringkasan)"
  defp export_report_label("cuti"), do: "Cuti (pengajuan)"
  defp export_report_label("cuti_saldo"), do: "Cuti (saldo)"
  defp export_report_label("payroll"), do: "Payroll (slip)"
  defp export_report_label("payroll_belum_ada_slip"), do: "Payroll (belum ada slip)"
  defp export_report_label("karyawan"), do: "Data karyawan"
  defp export_report_label("harian21"), do: "Harian 21 hari"
  defp export_report_label("appraisal"), do: "Appraisal (hasil per peserta)"
  defp export_report_label("appraisal_distribusi"), do: "Appraisal (distribusi kategori)"
  defp export_report_label("appraisal_ringkasan"), do: "Appraisal (ringkasan progres)"
  defp export_report_label(other), do: other

  # Ringkasan filter unduhan terbaca manusia, bukan inspect map mentah.
  defp format_export_filters(filters) when is_map(filters) do
    summary =
      filters
      |> Enum.reject(fn {_key, value} -> value in [nil, ""] end)
      |> Enum.sort_by(fn {key, _value} -> to_string(key) end)
      |> Enum.map_join("; ", fn {key, value} -> "#{key}: #{format_export_value(value)}" end)

    if summary == "", do: "-", else: summary
  end

  defp format_export_filters(_filters), do: "-"

  defp format_export_value(true), do: "ya"
  defp format_export_value(false), do: "tidak"

  defp format_export_value(list) when is_list(list),
    do: Enum.map_join(list, ", ", &format_export_value/1)

  defp format_export_value(value), do: to_string(value)

  # Detail audit lama -> baru terbaca manusia, bukan inspect map mentah.
  defp format_detail(detail) when is_map(detail) do
    detail
    |> Enum.sort()
    |> Enum.map_join("; ", fn
      {"from", from} -> "dari: #{format_value(from)}"
      {"to", to} -> "ke: #{format_value(to)}"
      {key, value} -> "#{key}: #{format_value(value)}"
    end)
  end

  defp format_detail(_), do: "-"

  defp format_value(nil), do: "-"
  defp format_value(true), do: "ya"
  defp format_value(false), do: "tidak"
  defp format_value([]), do: "(kosong)"
  defp format_value(list) when is_list(list), do: Enum.join(list, ", ")
  defp format_value(value), do: to_string(value)

  defp role_options(roles), do: Enum.map(roles, &{&1.name, &1.id})

  defp employee_options(employees) do
    [{"— tidak terhubung —", ""}] ++
      Enum.map(employees, &{"#{&1.name} (#{&1.employee_code})", &1.id})
  end

  defp linked_employee_id(employees, user) do
    case Enum.find(employees, &(&1.user_id == user.id)) do
      nil -> ""
      employee -> employee.id
    end
  end
end

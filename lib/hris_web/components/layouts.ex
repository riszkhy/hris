defmodule HrisWeb.Layouts do
  @moduledoc """
  This module holds layouts and related functionality
  used by your application.
  """
  use HrisWeb, :html

  # Embed all files in layouts/* within this module.
  # The default root.html.heex file contains the HTML
  # skeleton of your application, namely HTML headers
  # and other static content.
  embed_templates "layouts/*"

  # Enam menu sisi karyawan (FR-08). Lembur Saya tetap ada sebagai
  # menu tambahan di header desktop; enam menu ini yang tampil di
  # navigasi bawah HP.
  @employee_menus [
    {"/beranda-saya", "Beranda", "hero-home"},
    {"/profil-saya", "Profil", "hero-user-circle"},
    {"/absensi-saya", "Absensi", "hero-clock"},
    {"/shift-saya", "Shift", "hero-calendar-days"},
    {"/cuti-saya", "Cuti", "hero-sun"},
    {"/slip-gaji-saya", "Slip Gaji", "hero-banknotes"}
  ]

  # Menu modul (sidebar desktop + baris scroll mobile), Sprint 9/10:
  # {path, label, icon, permission} — tampil sesuai izin user.
  @module_menus [
    {"/hr", "Dashboard", "hero-squares-2x2", "dashboard.view"},
    {"/hr/karyawan", "Karyawan", "hero-users", "employees.view"},
    {"/hr/impor-karyawan", "Impor", "hero-arrow-up-tray", "employees.import"},
    {"/hr/departemen", "Departemen", "hero-building-office-2", "departments.manage"},
    {"/hr/jabatan", "Jabatan", "hero-briefcase", "departments.manage"},
    {"/hr/shift", "Shift", "hero-clock", "shifts.manage"},
    {"/hr/jadwal", "Jadwal", "hero-calendar-days", "schedules.manage"},
    {"/hr/absensi", "Absensi", "hero-clipboard-document-check", "attendance.view"},
    {"/hr/lembur", "Lembur", "hero-bolt", "overtime.view"},
    {"/hr/harian-21", "Harian 21", "hero-exclamation-triangle", "daily21.view"},
    {"/hr/cuti", "Cuti", "hero-sun", "leave.view"},
    {"/hr/penggajian", "Penggajian", "hero-banknotes", "payroll.view"},
    # Rekrutmen (Sprint 14): view atau manage (manage implisit baca).
    {"/hr/rekrutmen", "Rekrutmen", "hero-user-plus", ["recruitment.view", "recruitment.manage"]},
    # Appraisal (Sprint 15): view atau manage (manage implisit baca).
    {"/hr/appraisal", "Appraisal", "hero-chart-bar", ["appraisal.view", "appraisal.manage"]},
    # Pelatihan (Sprint 16): view atau manage (manage implisit baca).
    {"/hr/pelatihan", "Pelatihan", "hero-academic-cap", ["training.view", "training.manage"]},
    # Onboarding (Sprint 17): view atau manage (manage implisit baca).
    {"/hr/onboarding", "Onboarding", "hero-rocket-launch",
     ["onboarding.view", "onboarding.manage"]},
    # Offboarding (Sprint 18): view atau manage (manage implisit baca).
    {"/hr/offboarding", "Offboarding", "hero-arrow-right-start-on-rectangle",
     ["offboarding.view", "offboarding.manage"]},
    # Tukar Shift (Sprint 20): view atau manage.
    {"/hr/tukar-shift", "Tukar Shift", "hero-arrows-right-left",
     ["shift_swaps.view", "shift_swaps.manage"]},
    # K3 (Sprint 21): view atau manage.
    {"/hr/k3", "K3", "hero-shield-check", ["k3.view", "k3.manage"]},
    # Reimbursement (Sprint 24 FR-24).
    {"/hr/reimbursement", "Reimbursement", "hero-receipt-percent", "reimbursement.manage"},
    # Kasbon (Sprint 24 FR-25).
    {"/hr/kasbon", "Kasbon", "hero-banknotes", "loans.manage"}
  ]

  @atasan_menus [
    {"/atasan/lembur", "Lembur Bawahan", "hero-bolt"},
    {"/atasan/cuti", "Cuti Bawahan", "hero-sun"},
    {"/atasan/dokumen", "Dokumen Bawahan", "hero-folder-open"},
    {"/atasan/klaim", "Klaim Bawahan", "hero-receipt-percent"}
  ]

  @doc """
  Layout aplikasi (Sprint 9, porting design prototipe v0.3):
  sidebar hijau gelap di desktop (md ke atas) dengan menu berkelompok
  per peran dan penanda aktif kuning; di mobile header ringkas +
  baris menu peran scroll horizontal + navigasi bawah karyawan.
  Desktop (19 Des 2026): sidebar + konten menyatu dalam satu panel
  besar membulat (#app-panel), sidebar bisa di-collapse jadi ikon
  saja (tombol #sidebar-toggle, state localStorage, CSS di app.css
  membaca html[data-sidebar]). Mobile tidak berubah.
  """
  attr :flash, :map, required: true, doc: "the map of flash messages"

  attr :current_scope, :map,
    default: nil,
    doc: "the current [scope](https://phoenix.hexdocs.pm/scopes.html)"

  attr :current_path, :string,
    default: nil,
    doc: "path halaman aktif untuk penanda menu (prefix match sub-halaman)"

  slot :inner_block, required: true

  def app(assigns) do
    user = assigns.current_scope && assigns.current_scope.user

    flags = appraisal_flags(user)
    training_flags = training_flags(user)
    onboarding_flags = onboarding_flags(user)
    offboarding_flags = offboarding_flags(user)
    shift_swap_flags = shift_swap_flags(user)
    k3_flags = k3_flags(user)

    assigns =
      assigns
      |> assign(:employee_menus, @employee_menus)
      |> assign(:module_menus, visible_module_menus(user))
      |> assign(:appraisal_flags, flags)
      |> assign(:training_flags, training_flags)
      |> assign(
        :atasan_menus,
        atasan_menus(
          flags,
          training_flags,
          onboarding_flags,
          offboarding_flags,
          shift_swap_flags,
          k3_flags
        )
      )
      |> assign(:onboarding_flags, onboarding_flags)
      |> assign(:offboarding_flags, offboarding_flags)
      |> assign(:shift_swap_flags, shift_swap_flags)
      |> assign(:k3_flags, k3_flags)
      |> assign(:user, user)
      |> assign(
        :role_menus,
        role_menus(
          user,
          flags,
          training_flags,
          onboarding_flags,
          offboarding_flags,
          shift_swap_flags,
          k3_flags
        )
      )
      |> assign(:pending_count, pending_count(user))
      |> assign(:notification_unread_count, notification_unread_count(user))

    ~H"""
    <%!-- Panel menyatu desktop: sidebar + konten satu panel membulat --%>
    <div
      id="app-panel"
      class={
        @user &&
          "md:m-4 md:flex md:items-stretch md:rounded-3xl md:bg-base-100 md:shadow-sm md:ring-1 md:ring-base-300/60"
      }
    >
      <%!-- Sidebar desktop --%>
      <aside
        :if={@user}
        id="app-sidebar"
        class="sidebar-panel sticky top-4 z-40 hidden h-[calc(100dvh-2rem)] w-64 shrink-0 flex-col self-start rounded-l-3xl bg-[#0b3d2e] text-white transition-[width] duration-200 md:flex"
      >
        <div class="sidebar-brand flex min-h-14 items-center gap-2 px-5 py-3">
          <a href="/" class="flex min-h-11 items-center gap-2" title="HRIS">
            <img
              src={~p"/images/icons/icon-192.png"}
              width="36"
              height="36"
              alt=""
              class="rounded-lg"
            />
            <span class="sidebar-label text-lg font-bold tracking-wide">HRIS</span>
            <span class="sidebar-label badge badge-warning badge-sm font-semibold">v0.3</span>
          </a>
          <.live_component
            module={HrisWeb.NotificationBellComponent}
            id="sidebar-notifications"
            user_id={@user.id}
            unread_count={@notification_unread_count}
            class="sidebar-bell relative ms-auto inline-flex min-h-11 min-w-11 items-center justify-center rounded-lg hover:bg-white/10"
          />
          <button
            type="button"
            id="sidebar-toggle"
            class="inline-flex min-h-11 min-w-11 items-center justify-center rounded-lg hover:bg-white/10"
            aria-label="Ciutkan sidebar"
            aria-expanded="true"
            aria-controls="app-sidebar"
            title="Ciutkan / lebarkan sidebar"
          >
            <.icon name="hero-chevron-double-left" class="sidebar-toggle-icon size-5" />
          </button>
        </div>

        <nav class="sidebar-nav flex-1 overflow-y-auto px-3 pb-4" aria-label="Menu utama">
          <.menu_group
            :if={@module_menus != []}
            title="Modul"
            menus={@module_menus}
            current_path={@current_path}
          />
          <.menu_group
            :if={show_atasan_menus?(@user)}
            title="Atasan"
            menus={@atasan_menus}
            current_path={@current_path}
          />
          <div :if={Hris.Authorization.system_admin?(@user)}>
            <p class="sidebar-group-title px-2 pt-4 pb-1 text-[11px] font-semibold tracking-widest text-white/50 uppercase">
              System Admin
            </p>
            <.link
              navigate={~p"/setting/pengguna"}
              id="sidebar-setting"
              title="Setting"
              class={[
                "sidebar-link relative flex min-h-11 items-center gap-3 rounded-lg px-3 py-2 text-sm hover:bg-white/10",
                menu_active?(@current_path, "/setting") &&
                  "bg-yellow-400 font-semibold text-[#0b3d2e] hover:bg-yellow-400"
              ]}
            >
              <.icon name="hero-cog-6-tooth" class="size-5 shrink-0" />
              <span class="sidebar-label">Setting</span>
              <span
                :if={@pending_count > 0}
                class="sidebar-badge badge badge-warning badge-sm ms-auto"
              >
                {@pending_count}
              </span>
            </.link>
          </div>
          <.menu_group
            title="Saya"
            menus={
              employee_sidebar_menus(
                @appraisal_flags,
                @training_flags,
                @onboarding_flags,
                @offboarding_flags,
                @shift_swap_flags,
                @k3_flags
              )
            }
            current_path={@current_path}
          />
        </nav>

        <div class="sidebar-footer border-t border-white/15 px-5 py-3 text-sm">
          <p class="sidebar-label truncate font-medium" title={@user.email}>{@user.email}</p>
          <p class="sidebar-label text-white/60">{role_label(@user)}</p>
          <div class="sidebar-footer-actions mt-2 flex items-center gap-3">
            <.link
              href={~p"/users/settings"}
              title="Pengaturan"
              class="sidebar-link inline-flex min-h-11 items-center gap-2 hover:underline"
            >
              <.icon name="hero-cog-6-tooth" class="size-5 shrink-0" />
              <span class="sidebar-label">Pengaturan</span>
            </.link>
            <.link
              href={~p"/users/log-out"}
              method="delete"
              title="Keluar"
              class="sidebar-link inline-flex min-h-11 items-center gap-2 hover:underline"
            >
              <.icon name="hero-arrow-right-start-on-rectangle" class="size-5 shrink-0" />
              <span class="sidebar-label">Keluar</span>
            </.link>
            <div class="sidebar-label ms-auto"><.theme_toggle /></div>
          </div>
        </div>
      </aside>

      <%!-- Header mobile --%>
      <header class="bg-[#0b3d2e] text-white md:hidden">
        <div class="flex items-center gap-2 px-4 py-2">
          <a href="/" class="flex min-h-11 items-center gap-2">
            <img src={~p"/images/icons/icon-192.png"} width="32" height="32" alt="" class="rounded" />
            <span class="text-base font-bold tracking-wide">HRIS</span>
          </a>
          <div class="ms-auto flex items-center gap-2">
            <.live_component
              :if={@user}
              module={HrisWeb.NotificationBellComponent}
              id="mobile-notifications"
              user_id={@user.id}
              unread_count={@notification_unread_count}
              class="relative inline-flex min-h-11 min-w-11 items-center justify-center rounded-lg hover:bg-white/10"
            />
            <.theme_toggle />
            <.link
              :if={@user}
              href={~p"/users/log-out"}
              method="delete"
              class="inline-flex min-h-11 items-center px-2 text-sm hover:underline"
            >
              Keluar
            </.link>
          </div>
        </div>
        <nav
          :if={@role_menus != []}
          id="mobile-role-nav"
          class="overflow-x-auto border-t border-white/15"
          aria-label="Menu peran"
        >
          <ul class="flex items-center gap-1 px-2 py-1 text-sm whitespace-nowrap">
            <li :for={{path, label, _icon} <- @role_menus}>
              <.link
                navigate={path}
                class={[
                  "inline-flex min-h-11 items-center rounded-full px-3 py-2 hover:bg-white/10",
                  menu_active?(@current_path, path) &&
                    "bg-yellow-400 font-semibold text-[#0b3d2e] hover:bg-yellow-400"
                ]}
              >
                {label}
              </.link>
            </li>
          </ul>
        </nav>
      </header>

      <main class="min-w-0 flex-1 px-4 py-6 pb-24 sm:px-6 md:py-6 md:pb-10 lg:px-8">
        <div class="mx-auto max-w-6xl">
          <%!-- Di desktop kartu ini melebur ke panel; di mobile tetap kartu --%>
          <div class="card bg-base-100 shadow-sm ring-1 ring-base-300/60 md:bg-transparent md:shadow-none md:ring-0">
            <div class="card-body gap-4 p-4 sm:p-6 md:p-2">
              {render_slot(@inner_block)}
            </div>
          </div>
        </div>
      </main>
    </div>

    <nav
      :if={@user}
      id="employee-bottom-nav"
      class="fixed inset-x-0 bottom-0 z-40 border-t border-white/15 bg-[#0b3d2e] text-white md:hidden"
      aria-label="Menu karyawan"
    >
      <ul class="grid grid-cols-6">
        <li :for={{path, label, icon} <- @employee_menus}>
          <.link
            navigate={path}
            class={[
              "flex min-h-14 flex-col items-center justify-center gap-0.5 px-1 py-2 text-[11px] leading-tight",
              menu_active?(@current_path, path) && "bg-yellow-400 font-semibold text-[#0b3d2e]"
            ]}
          >
            <.icon name={icon} class="size-5" />
            <span>{label}</span>
          </.link>
        </li>
      </ul>
    </nav>

    <.flash_group flash={@flash} />
    """
  end

  attr :title, :string, required: true
  attr :menus, :list, required: true
  attr :current_path, :string, default: nil

  defp menu_group(assigns) do
    ~H"""
    <p class="sidebar-group-title px-2 pt-4 pb-1 text-[11px] font-semibold tracking-widest text-white/50 uppercase">
      {@title}
    </p>
    <ul class="space-y-0.5">
      <li :for={{path, label, icon} <- @menus}>
        <.link
          navigate={path}
          title={label}
          class={[
            "sidebar-link relative flex min-h-11 items-center gap-3 rounded-lg px-3 py-2 text-sm hover:bg-white/10",
            menu_active?(@current_path, path) &&
              "bg-yellow-400 font-semibold text-[#0b3d2e] hover:bg-yellow-400"
          ]}
        >
          <.icon name={icon} class="size-5 shrink-0" />
          <span class="sidebar-label">{label}</span>
        </.link>
      </li>
    </ul>
    """
  end

  defp appraisal_flags(nil), do: %{employee: false, atasan: false}
  defp appraisal_flags(user), do: Hris.Appraisal.menu_flags(user)

  defp training_flags(nil), do: %{employee: false, atasan: false}
  defp training_flags(user), do: Hris.Training.menu_flags(user)

  defp onboarding_flags(nil), do: %{employee: false, atasan: false}
  defp onboarding_flags(user), do: Hris.Onboarding.menu_flags(user)

  defp offboarding_flags(nil), do: %{employee: false, atasan: false}
  defp offboarding_flags(user), do: Hris.Offboarding.menu_flags(user)

  defp shift_swap_flags(nil), do: %{employee: false, atasan: false}
  defp shift_swap_flags(user), do: Hris.ShiftSwaps.menu_flags(user)

  defp k3_flags(nil), do: %{employee: false, atasan: false}
  defp k3_flags(user), do: Hris.Safety.menu_flags(user)

  # Appraisal Bawahan (Sprint 15) hanya tampil bila punya bawahan
  # langsung atau menjadi penilai peserta siklus berjalan.
  # Pelatihan Bawahan (Sprint 16) hanya bila punya bawahan aktif.
  defp atasan_menus(
         flags,
         training_flags,
         onboarding_flags,
         offboarding_flags,
         shift_swap_flags,
         k3_flags
       ) do
    menus = @atasan_menus

    menus =
      if flags.atasan do
        menus ++ [{"/atasan/appraisal", "Appraisal Bawahan", "hero-chart-bar"}]
      else
        menus
      end

    menus =
      if training_flags.atasan do
        menus ++ [{"/atasan/pelatihan", "Pelatihan Bawahan", "hero-academic-cap"}]
      else
        menus
      end

    # Onboarding Bawahan (Sprint 17) hanya bila ada bawahan
    # snapshot yang onboardingnya berjalan.
    menus =
      if onboarding_flags.atasan do
        menus ++ [{"/atasan/onboarding", "Onboarding Bawahan", "hero-rocket-launch"}]
      else
        menus
      end

    # Offboarding Bawahan (Sprint 18) hanya bila ada bawahan
    # snapshot yang offboardingnya berjalan.
    menus =
      if offboarding_flags.atasan do
        menus ++
          [{"/atasan/offboarding", "Offboarding Bawahan", "hero-arrow-right-start-on-rectangle"}]
      else
        menus
      end

    # Tukar Shift Bawahan (Sprint 20) hanya bila punya bawahan
    # langsung aktif.
    menus =
      if shift_swap_flags.atasan do
        menus ++ [{"/atasan/tukar-shift", "Tukar Shift Bawahan", "hero-arrows-right-left"}]
      else
        menus
      end

    # K3 Departemen (Sprint 21) hanya bila punya bawahan langsung.
    if k3_flags.atasan do
      menus ++ [{"/atasan/k3", "K3 Departemen Saya", "hero-shield-check"}]
    else
      menus
    end
  end

  defp employee_sidebar_menus(
         appraisal_flags,
         training_flags,
         onboarding_flags,
         offboarding_flags,
         shift_swap_flags,
         k3_flags
       ) do
    # Navigasi bawah HP tetap 6 menu FR-08; Lembur Saya + Dokumen
    # Saya (Sprint 13) hanya sidebar desktop, pola yang sama.
    # Appraisal Saya (Sprint 15): hanya akun terhubung karyawan;
    # navigasi bawah HP tetap 6 menu.
    # Pelatihan Saya (Sprint 16): hanya akun terhubung karyawan;
    # navigasi bawah HP tetap 6 menu, mobile lewat Profil Saya.
    # Onboarding Saya (Sprint 17): hanya bila onboarding berjalan
    # miliknya/tugas ditunjuk; navigasi bawah HP tetap 6 menu.
    # Offboarding Saya (Sprint 18): hanya bila offboarding
    # berjalan miliknya dikabari/tugas ditunjuk; bawah HP tetap 6.
    # Tukar Shift (Sprint 20): akun terhubung karyawan; sidebar
    # desktop + baris menu mobile, navigasi bawah HP tetap 6.
    # Lapor K3 (Sprint 21): pemegang k3.report; sidebar desktop +
    # baris menu mobile, navigasi bawah HP tetap 6 menu.
    Enum.map(@employee_menus, fn {path, label, icon} -> {path, label <> " Saya", icon} end) ++
      [
        {"/lembur-saya", "Lembur Saya", "hero-bolt"},
        {"/dokumen-saya", "Dokumen Saya", "hero-folder-open"},
        # Klaim & Kasbon Saya (Sprint 24 FR-24/25): sidebar
        # desktop + Beranda/Profil mobile, bawah HP tetap 6.
        {"/klaim-saya", "Klaim & Kasbon Saya", "hero-receipt-percent"},
        # Interview Saya (Sprint 14): sidebar desktop saja, navigasi
        # bawah HP tetap 6 menu.
        {"/interview-saya", "Interview Saya", "hero-chat-bubble-left-right"}
      ] ++
      if(appraisal_flags.employee,
        do: [{"/appraisal-saya", "Appraisal Saya", "hero-chart-bar"}],
        else: []
      ) ++
      if(training_flags.employee,
        do: [{"/pelatihan-saya", "Pelatihan Saya", "hero-academic-cap"}],
        else: []
      ) ++
      if(onboarding_flags.employee,
        do: [{"/onboarding-saya", "Onboarding Saya", "hero-rocket-launch"}],
        else: []
      ) ++
      if(offboarding_flags.employee,
        do: [
          {"/offboarding-saya", "Offboarding Saya", "hero-arrow-right-start-on-rectangle"}
        ],
        else: []
      ) ++
      if(shift_swap_flags.employee,
        do: [{"/tukar-shift", "Tukar Shift", "hero-arrows-right-left"}],
        else: []
      ) ++
      if(k3_flags.employee,
        do: [{"/lapor-k3", "Lapor K3", "hero-shield-check"}],
        else: []
      )
  end

  defp visible_module_menus(nil), do: []

  defp visible_module_menus(user) do
    for {path, label, icon, permission} <- @module_menus,
        menu_permission?(user, permission),
        do: {path, label, icon}
  end

  # Izin menu boleh satu string atau daftar (salah satu cukup),
  # mis. Rekrutmen view/manage.
  defp menu_permission?(user, permissions) when is_list(permissions) do
    Enum.any?(permissions, &Hris.Authorization.can?(user, &1))
  end

  defp menu_permission?(user, permission), do: Hris.Authorization.can?(user, permission)

  defp show_atasan_menus?(user) do
    Hris.Authorization.system_admin?(user) ||
      Hris.Authorization.role_slug(user) in ["atasan", "hr"] ||
      Hris.Authorization.can?(user, "overtime.view") ||
      Hris.Authorization.can?(user, "leave.view")
  end

  defp role_menus(
         nil,
         _flags,
         _training_flags,
         _onboarding_flags,
         _offboarding_flags,
         _shift_swap_flags,
         _k3_flags
       ),
       do: []

  defp role_menus(
         user,
         flags,
         training_flags,
         onboarding_flags,
         offboarding_flags,
         shift_swap_flags,
         k3_flags
       ) do
    menus = visible_module_menus(user)

    menus =
      if show_atasan_menus?(user),
        do:
          menus ++
            atasan_menus(
              flags,
              training_flags,
              onboarding_flags,
              offboarding_flags,
              shift_swap_flags,
              k3_flags
            ),
        else: menus

    menus =
      if flags.employee do
        menus ++ [{"/appraisal-saya", "Appraisal Saya", "hero-chart-bar"}]
      else
        menus
      end

    menus =
      if training_flags.employee do
        menus ++ [{"/pelatihan-saya", "Pelatihan Saya", "hero-academic-cap"}]
      else
        menus
      end

    menus =
      if onboarding_flags.employee do
        menus ++ [{"/onboarding-saya", "Onboarding Saya", "hero-rocket-launch"}]
      else
        menus
      end

    menus =
      if offboarding_flags.employee do
        menus ++
          [{"/offboarding-saya", "Offboarding Saya", "hero-arrow-right-start-on-rectangle"}]
      else
        menus
      end

    menus =
      if shift_swap_flags.employee do
        menus ++ [{"/tukar-shift", "Tukar Shift", "hero-arrows-right-left"}]
      else
        menus
      end

    menus =
      if k3_flags.employee do
        menus ++ [{"/lapor-k3", "Lapor K3", "hero-shield-check"}]
      else
        menus
      end

    if Hris.Authorization.system_admin?(user) do
      menus ++ [{"/setting/pengguna", "Setting", "hero-cog-6-tooth"}]
    else
      menus
    end
  end

  defp notification_unread_count(nil), do: 0

  defp notification_unread_count(user) do
    Hris.Notifications.unread_count(user.id)
  end

  defp pending_count(user) do
    if user && Hris.Authorization.system_admin?(user), do: Hris.Setting.pending_count(), else: 0
  end

  defp role_label(%{role: %Hris.Accounts.Role{name: name}}), do: name
  defp role_label(_user), do: "-"

  # Penanda aktif: exact untuk dashboard /hr, prefix untuk sub-halaman
  # (mis. /hr/karyawan/baru dan /hr/karyawan/3/edit aktif di Karyawan).
  defp menu_active?(nil, _path), do: false
  defp menu_active?(current, "/hr"), do: current == "/hr"

  defp menu_active?(current, path),
    do: current == path or String.starts_with?(current, path <> "/")

  @doc """
  Shows the flash group with standard titles and content.

  ## Examples

      <.flash_group flash={@flash} />
  """
  attr :flash, :map, required: true, doc: "the map of flash messages"
  attr :id, :string, default: "flash-group", doc: "the optional id of flash container"

  def flash_group(assigns) do
    ~H"""
    <div id={@id} aria-live="polite">
      <.flash kind={:info} flash={@flash} />
      <.flash kind={:error} flash={@flash} />

      <.flash
        id="client-error"
        kind={:error}
        title={gettext("We can't find the internet")}
        phx-disconnected={
          show(".phx-client-error #client-error")
          |> JS.remove_attribute("hidden", to: ".phx-client-error #client-error")
        }
        phx-connected={hide("#client-error") |> JS.set_attribute({"hidden", ""})}
        hidden
      >
        {gettext("Attempting to reconnect")}
        <.icon name="hero-arrow-path" class="ml-1 size-3 motion-safe:animate-spin" />
      </.flash>

      <.flash
        id="server-error"
        kind={:error}
        title={gettext("Something went wrong!")}
        phx-disconnected={
          show(".phx-server-error #server-error")
          |> JS.remove_attribute("hidden", to: ".phx-server-error #server-error")
        }
        phx-connected={hide("#server-error") |> JS.set_attribute({"hidden", ""})}
        hidden
      >
        {gettext("Attempting to reconnect")}
        <.icon name="hero-arrow-path" class="ml-1 size-3 motion-safe:animate-spin" />
      </.flash>
    </div>
    """
  end

  @doc """
  Provides dark vs light theme toggle based on themes defined in app.css.

  See <head> in root.html.heex which applies the theme before page load.
  """
  def theme_toggle(assigns) do
    ~H"""
    <div class="card relative flex flex-row items-center border-2 border-base-300 bg-base-300 rounded-full">
      <div class="absolute w-1/3 h-full rounded-full border-1 border-base-200 bg-base-100 brightness-200 left-0 [[data-theme=light]_&]:left-1/3 [[data-theme=dark]_&]:left-2/3 [[data-theme-source=system]_&]:!left-0 transition-[left]" />

      <button
        class="flex p-2 cursor-pointer w-1/3"
        phx-click={JS.dispatch("phx:set-theme")}
        data-phx-theme="system"
      >
        <.icon name="hero-computer-desktop-micro" class="size-4 opacity-75 hover:opacity-100" />
      </button>

      <button
        class="flex p-2 cursor-pointer w-1/3"
        phx-click={JS.dispatch("phx:set-theme")}
        data-phx-theme="light"
      >
        <.icon name="hero-sun-micro" class="size-4 opacity-75 hover:opacity-100" />
      </button>

      <button
        class="flex p-2 cursor-pointer w-1/3"
        phx-click={JS.dispatch("phx:set-theme")}
        data-phx-theme="dark"
      >
        <.icon name="hero-moon-micro" class="size-4 opacity-75 hover:opacity-100" />
      </button>
    </div>
    """
  end
end

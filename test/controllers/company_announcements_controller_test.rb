# frozen_string_literal: true

require "test_helper"

class CompanyAnnouncementsControllerTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  setup do
    Rails.cache.clear

    @owner = User.create!(
      name: "Diana Cruz",
      email: "owner_ann_#{SecureRandom.hex(4)}@example.com",
      password: "Password123!@#Secure",
      password_confirmation: "Password123!@#Secure"
    )
    @company = Company.create!(
      name: "Meridian Tax Group",
      country: "Philippines",
      user: @owner
    )
    @owner.update_column(:company_id, @company.id)

    @admin_member = User.create!(
      name: "Rafael Tan",
      email: "admin_ann_#{SecureRandom.hex(4)}@example.com",
      password: "Password123!@#Secure",
      password_confirmation: "Password123!@#Secure"
    )
    @company.company_memberships.create!(user: @admin_member, role: "admin", invited_by: @owner)
    @admin_member.update_column(:company_id, @company.id)

    @regular_member = User.create!(
      name: "Mia Villanueva",
      email: "member_ann_#{SecureRandom.hex(4)}@example.com",
      password: "Password123!@#Secure",
      password_confirmation: "Password123!@#Secure"
    )
    @company.company_memberships.create!(user: @regular_member, role: "member", invited_by: @owner)
    @regular_member.update_column(:company_id, @company.id)

    @partner = User.create!(
      name: "Paolo Garcia",
      email: "partner_ann_#{SecureRandom.hex(4)}@example.com",
      password: "Password123!@#Secure",
      password_confirmation: "Password123!@#Secure"
    )
    @partner_company = Company.create!(
      name: "Pacific Freight Partners",
      country: "Philippines",
      user: @partner
    )
    @partner.update_column(:company_id, @partner_company.id)

    # Mutual approved network connection between @owner/@company and @partner/@partner_company
    @owner.networks.create!(company: @partner_company, status: "approved")
    @partner.networks.create!(company: @company, status: "approved")

    @outsider = User.create!(
      name: "Outsider Person",
      email: "outsider_ann_#{SecureRandom.hex(4)}@example.com",
      password: "Password123!@#Secure",
      password_confirmation: "Password123!@#Secure"
    )
    @outsider_company = Company.create!(
      name: "Unconnected Holdings",
      country: "Philippines",
      user: @outsider
    )
    @outsider.update_column(:company_id, @outsider_company.id)
    # Pending (unapproved) request must NOT grant access to partner announcements
    @outsider.networks.create!(company: @company, status: "pending")
  end

  test "renders Conversations and Announcements switcher under Messages and keeps Messages sidenav active" do
    sign_in @owner

    get messages_path
    assert_response :success
    assert_select "#messages_subnav_conversations.is-active", count: 1
    assert_select "#messages_subnav_announcements[href=?]", company_announcements_path
    assert_select "#messages_subnav_manage_announcements[href=?]", company_announcements_path(manage: "1")
    assert_select "#messages_announcements_strip h2", text: "Company Announcements"

    # Company Profile (/companies) must NOT render Company Announcements
    get companies_path(id: @company.slug)
    assert_response :success
    assert_select "#company-announcements-section", count: 0

    get company_announcements_path
    assert_response :success
    assert_includes response.headers["Cache-Control"], "no-store"
    assert_select ".app-menu-list li[data-nav-item='messages'].app-active", count: 1
    assert_select "#messages_subnav_announcements.is-active", count: 1
    assert_select "#toggle_new_announcement_btn", count: 1
  end

  test "enforces strict audience scoping between team-only, connected partners, and unapproved outsiders" do
    sign_in @owner

    # 1. Publish Team-Only announcement -> notifies @admin_member and @regular_member, NOT @partner or @outsider
    assert_difference -> { CompanyAnnouncement.count }, 1 do
      assert_difference -> { @regular_member.notifications.where(action: "company_announcement_published").count }, 1 do
        assert_no_difference -> { @partner.notifications.count } do
          post company_announcements_path, params: {
            company_announcement: {
              company_id: @company.id,
              title: "Internal Payroll & Tax Filing Cutoff",
              body: "Submit internal expense receipts before Friday 5 PM.",
              audience: "team",
              category: "billing",
              pinned: "0"
            }
          }
        end
      end
    end
    assert_redirected_to company_announcements_path(anchor: "company_announcement_#{CompanyAnnouncement.last.id}")

    # 2. Publish Partners & Team announcement -> notifies both team members and approved partner, NOT pending outsider
    assert_difference -> { CompanyAnnouncement.count }, 1 do
      assert_difference -> { @partner.notifications.where(action: "company_announcement_published").count }, 1 do
        assert_no_difference -> { @outsider.notifications.count } do
          post company_announcements_path, params: {
            company_announcement: {
              company_id: @company.id,
              title: "Holiday Remittance Schedule",
              body: "Our AP desk will process settlements through Dec 23.",
              audience: "all",
              category: "urgent",
              pinned: "1"
            }
          }
        end
      end
    end
    sign_out @owner

    # 3. Regular team member sees BOTH announcements (with pinned one first) and sees unread badge in sidenav, without New Announcement button
    sign_in @regular_member
    get company_announcements_path
    assert_response :success
    assert_select "#toggle_new_announcement_btn", count: 0
    assert_select ".app-menu-list li[data-nav-item='messages'] .badge", text: "2"

    titles = css_select("#company_announcements_list .ann-item-title").map { |el| el.text.strip }
    assert_equal [ "Holiday Remittance Schedule", "Internal Payroll & Tax Filing Cutoff" ], titles
    sign_out @regular_member

    # 4. Connected partner sees ONLY the partner-visible announcement (never the internal team-only one)
    sign_in @partner
    get company_announcements_path
    assert_response :success
    partner_titles = css_select("#company_announcements_list .ann-item-title").map { |el| el.text.strip }
    assert_equal [ "Holiday Remittance Schedule" ], partner_titles
    refute_includes response.body, "Internal Payroll & Tax Filing Cutoff"

    get company_announcements_path(filter: "partners")
    assert_response :success
    assert_select "#company_announcements_list .ann-feed-item", count: 1
    sign_out @partner

    # 5. Unapproved/unrelated outsider sees NEITHER announcement
    sign_in @outsider
    get company_announcements_path
    assert_response :success
    assert_select "#announcements_empty_state", count: 1
    refute_includes response.body, "Holiday Remittance Schedule"
    refute_includes response.body, "Internal Payroll & Tax Filing Cutoff"
  end

  test "supports full Company Announcement management exclusively on Messages page (/messages/announcements?manage=1) and blocks unauthorized mutations" do
    # Company admin manages announcements directly on /messages/announcements?manage=1
    sign_in @admin_member
    get company_announcements_path(manage: "1")
    assert_response :success
    assert_select ".app-menu-list li[data-nav-item='messages'].app-active", count: 1
    assert_select "#messages_subnav_manage_announcements.is-active", count: 1
    assert_select "#new_announcement_composer:not(.d-none)", count: 1

    assert_difference -> { @company.company_announcements.count }, 1 do
      post company_announcements_path(manage: "1"), params: {
        company_announcement: {
          company_id: @company.id,
          title: "New Bank Account for Wire Settlements",
          body: "Updated BDO corporate account details effective Monday.",
          audience: "partners",
          category: "billing",
          pinned: "0"
        }
      }
    end
    announcement = CompanyAnnouncement.order(:id).last
    assert_redirected_to company_announcements_path(manage: "1", anchor: "company_announcement_#{announcement.id}")
    follow_redirect!
    assert_response :success
    assert_select "#company_announcement_#{announcement.id}", text: /1 read/

    # Announcement also surfaces on the main /messages page Company Announcements strip
    get messages_path
    assert_response :success
    assert_select "#messages_announcements_strip #messages_strip_announcement_#{announcement.id}",
                  text: /New Bank Account for Wire Settlements/
    sign_out @admin_member

    # Regular member without managed companies cannot open ?manage=1 or mutate announcements
    sign_in @regular_member
    get company_announcements_path(manage: "1")
    assert_redirected_to company_announcements_path
    assert_match(/Not authorized/i, flash[:alert])
    sign_out @regular_member

    # Regular member and partner cannot create, edit, pin, or delete announcements for @company
    [ @regular_member, @partner, @outsider ].each do |unprivileged_user|
      sign_in unprivileged_user

      assert_no_difference -> { CompanyAnnouncement.count } do
        post company_announcements_path, params: {
          company_announcement: {
            company_id: @company.id,
            title: "Unauthorized Post",
            body: "Should fail",
            audience: "team",
            category: "general"
          }
        }
      end

      patch company_announcement_path(announcement), params: {
        company_announcement: { title: "Tampered Title", body: "Tampered", audience: "team", category: "general" }
      }
      assert_equal "New Bank Account for Wire Settlements", announcement.reload.title

      patch toggle_pin_company_announcement_path(announcement)
      assert_equal false, announcement.reload.pinned?

      assert_no_difference -> { CompanyAnnouncement.count } do
        delete company_announcement_path(announcement)
      end

      sign_out unprivileged_user
    end

    # Owner pins, edits (with XSS-safe rendering), and deletes from Manage Announcements mode
    sign_in @owner
    patch toggle_pin_company_announcement_path(announcement, manage: "1")
    assert_redirected_to company_announcements_path(manage: "1", anchor: "company_announcement_#{announcement.id}")
    assert_equal true, announcement.reload.pinned?

    get edit_company_announcement_path(announcement, manage: "1")
    assert_response :success
    assert_select "#messages_subnav_manage_announcements.is-active", count: 1
    assert_select "form#edit_company_announcement_form", count: 1

    patch company_announcement_path(announcement, manage: "1"), params: {
      company_announcement: {
        title: "Updated Settlement Notice <script>alert(1)</script>",
        body: "Revised banking cutoffs & instructions.",
        audience: "all",
        category: "urgent",
        pinned: "1"
      }
    }
    assert_redirected_to company_announcements_path(manage: "1", anchor: "company_announcement_#{announcement.id}")
    follow_redirect!
    assert_response :success
    refute_includes response.body, "<script>alert(1)</script>"
    assert_includes response.body, "&lt;script&gt;alert(1)&lt;/script&gt;"

    assert_difference -> { CompanyAnnouncement.count }, -1 do
      delete company_announcement_path(announcement, manage: "1")
    end
    assert_redirected_to company_announcements_path(manage: "1")
    assert_equal 0, Notification.where(notifiable_type: "CompanyAnnouncement", notifiable_id: announcement.id).count
  end

  test "tracks individual mark_read and mark_all_read and anonymizes author on account deletion" do
    ann1 = @company.company_announcements.create!(
      author: @admin_member,
      author_name: @admin_member.display_name,
      title: "First Team Update",
      body: "Body one",
      audience: "team",
      category: "general"
    )
    ann2 = @company.company_announcements.create!(
      author: @owner,
      author_name: @owner.display_name,
      title: "Second Team Update",
      body: "Body two",
      audience: "team",
      category: "billing"
    )
    NotificationService.notify_company_announcement_published(ann1)
    NotificationService.notify_company_announcement_published(ann2)

    sign_in @regular_member
    assert_equal 2, @regular_member.unread_announcements_count

    patch mark_read_company_announcement_path(ann1)
    assert_equal 1, @regular_member.reload.unread_announcements_count

    post mark_all_read_company_announcements_path
    assert_equal 0, @regular_member.reload.unread_announcements_count
    assert_equal 0, @regular_member.notifications.unread.where(action: "company_announcement_published").count
    sign_out @regular_member

    # Admin author deletes personal account -> announcement survives on @company with original author_name preserved
    admin_display_name = @admin_member.display_name
    @admin_member.permanently_delete_account!
    ann1.reload
    assert_nil ann1.author_id
    assert_equal admin_display_name, ann1.author_name
  end
end

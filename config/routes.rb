Rails.application.routes.draw do
  resources :locations do
    collection do
      post :bulk_action
    end
  end
  resources :networks, only: [:index, :create, :destroy] do
    collection do
      post :invite
    end
    member do
      patch :approve
      patch :reject
      post :resend
    end
  end
  get  "networks/requests/review",  to: "network_requests#show",    as: :review_network_request
  post "networks/requests/respond", to: "network_requests#respond", as: :respond_network_request
  get "invoices/index"
  resources :tax_rates, only: [:create, :update, :destroy]
  resources :units, only: [:create, :destroy]
  devise_for :users, controllers: {
    registrations: 'users/registrations',
    passwords: "users/passwords",
    sessions: "users/sessions"
  }

  # Alias to create a clean /profile/edit route
  as :user do
    get    'profile/edit' => 'users/registrations#edit',   as: :edit_profile
    patch  'profile/edit' => 'users/registrations#update', as: :profile
    put    'profile/edit' => 'users/registrations#update'
    patch  'profile/theme' => 'users/themes#update', as: :update_theme
    post   'profile/deletion' => 'users/account_deletions#create', as: :profile_deletion
    delete 'profile/deletion' => 'users/account_deletions#cancel'
    get    'profile/deletion/confirm' => 'users/account_deletions#show', as: :confirm_profile_deletion
    delete 'profile/deletion/confirm' => 'users/account_deletions#destroy'
  end

  root "dashboards#index"
  get "dashboard", to: "dashboards#index", as: :dashboard
  get "dashboards/analytics_data", to: "dashboards#analytics_data", as: :dashboards_analytics_data
  get "tax_submissions/home", to: "tax_submissions#home", as: :tax_submissions_home
  
  get "invoices/fetch_eligible", to: "invoices#eligible_invoices"

  resources :tax_submissions, only: [:index, :new, :create, :show, :destroy, :update] do
    collection do
      get :fetch_invoices
      post :bulk_action
    end
  end

  namespace :admin do
    resources :tax_submissions, only: [:index, :show, :update] do
      collection do
        post :bulk_action
      end
    end
  end

  resources :invoices do
    collection do
      post :create_and_send
      post :preview
      get :datatable_data  # Server-side processing endpoint
      get :export_csv      # CSV export endpoint for filtered records
      post :bulk_action    # Bulk actions endpoint
    end
    member do
      patch :approve
      patch :reject
      patch :archive
      patch :unarchive
      patch :mark_as_paid
      patch :mark_as_partially_paid
      post  :record_payment
      post  :duplicate_as_purchase
      get   :pdf_partial
    end
    resources :payments, only: [:index, :create, :destroy]
    resources :messages, only: [:create], controller: "invoice_messages" do
      get "attachments/:attachment_id", on: :member, action: :download_attachment, as: :attachment
    end
    resources :participants, only: [:index, :create, :destroy], controller: "invoice_conversation_participants"
  end


  resources :companies do
    resources :recommendations, only: [:create]
    resources :memberships, only: [:update, :destroy], controller: "company_memberships"
    resources :invitations, only: [:create, :destroy], controller: "company_invitations" do
      member do
        post :resend
      end
    end
  end
  get  "company_invitations/review",  to: "company_invitations#review",  as: :review_company_invitation
  post "company_invitations/respond", to: "company_invitations#respond", as: :respond_company_invitation



  resources :messages, only: [:index]
  scope path: "messages" do
    resources :announcements,
              controller: "company_announcements",
              as: :company_announcements,
              only: [:index, :create, :edit, :update, :destroy] do
      collection do
        post :mark_all_read
      end
      member do
        patch :toggle_pin
        patch :mark_read
      end
    end
  end

  resources :notifications, only: [:index] do
    collection do
      post :mark_all_as_read
      post :bulk_action
      get :dropdown
    end
    member do
      patch :mark_as_read
      patch :mark_as_unread
      delete :destroy
      get :click
    end
  end

  resources :activities, only: [:index]

  get "up" => "rails/health#show", as: :rails_health_check
  get "manifest" => "rails/pwa#manifest", as: :pwa_manifest

  resources :subscriptions, only: [:index, :show] do
    collection do
      post :bulk_action
    end
    member do
      patch :cancel
      patch :cancel_item
      post :add_mid_cycle_item
      post :retry_invoicing
    end
  end

  resources :price_adjustments, only: [:show]

  post "undo", to: "undos#create", as: :undo_action

  # Catch-all route for 404 errors 
  match "*path", to: "errors#not_found", via: :all, constraints: ->(req) { !req.path.start_with?("/rails/active_storage") }
end

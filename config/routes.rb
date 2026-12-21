Rails.application.routes.draw do
  # Liveness check for the container healthcheck: answered by a bare Rack
  # endpoint (no controller, session or database), so it only tells whether
  # Puma can still serve requests
  get(
    'healthz',
    to: proc { [200, { 'Content-Type' => 'text/plain', 'Cache-Control' => 'no-store' }, ['ok']] },
    as: :healthz
  )

  mount ActionCable.server => '/cable'

  if Rails.env.development?
    get 'dev', to: 'dev#index'
    get 'dev/autocomplete', to: 'dev#autocomplete'
  end

  # Dictionary lookups (proxy to the Perseus Digital Library)
  get(
    'dictionary/:service' => 'dictionary#show', as: :dictionary,
    constraints: { service: /xmlmorph|loadquery/ }
  )
  resources :tags do
    get :curator, on: :member
  end
  resources :name_tags, only: %i[create update destroy] do
    get :pending, on: :collection
  end
  # General configuration
  root(to: 'application#main')
  concern(:autocompletable) do
    get  :autocomplete, on: :collection
  end

  # Static pages
  namespace :page do
    %i[
      api about connect dashboard_map help initiative issues join
      news prize publications seqcode linkout status
      sandbox stats videos
    ].each { |i| get(i) }
    get('committee(/:term)', action: :committee, as: :committee)
  end
  get  'help' => 'page#help_index', as: :help_index
  get  'help/:topic' => 'page#help', as: :help

  # Users
  get  'sysusers(.:format)' => 'users#index', as: :users
  get  'sysusers/:username(.:format)' => 'users#show', as: :user
  post 'sysusers/:username(.:format)' => 'users#update'
  get  'dashboard(/:tab)' => 'users#dashboard', as: :dashboard
  get  'contributors' => 'users#contributor_request', as: :contributor_request
  post 'contributors' => 'users#contributor_apply', as: :contributor_apply
  post 'contributors/grant/:username' => 'users#contributor_grant', as: :contributor_grant
  post 'contributors/deny/:username' => 'users#contributor_deny', as: :contributor_deny
  get  'curators' => 'users#curator_request', as: :curator_request
  post 'curators' => 'users#curator_apply', as: :curator_apply
  post 'curators/grant/:username' => 'users#curator_grant', as: :curator_grant
  post 'curators/deny/:username' => 'users#curator_deny', as: :curator_deny
  post 'community_members' => 'users#community_member_update', as: :community_member_update
  post 'community_members/apply' => 'users#community_member_apply', as: :community_member_apply
  post 'community_members/grant/:username' => 'users#community_member_grant', as: :community_member_grant
  post 'community_members/deny/:username' => 'users#community_member_deny', as: :community_member_deny
  get 'community_members/active(.:format)' => 'users#community_members_active', as: :community_members_active
  devise_for(:users, controllers: { registrations: 'users/registrations' })

  namespace :wikispecies do
    get 'oauth/authorize', to: 'oauth#authorize'
    get 'oauth/callback', to: 'oauth#callback'
    delete 'oauth', to: 'oauth#disconnect', as: :oauth_disconnect
  end

  # Alerts (Notifications)
  resources(
    :notifications, path: 'alerts',
    only: %i[index show update destroy]
  ) do
    collection do
      post :all_seen
      post :all_destroy
    end
    member do
      post :toggle_seen
    end
  end

  # Names
  # --> Index
  get  'type-genomes(.:format)' => 'names#type_genomes', as: :name_type_genomes
  # --> Standard resources
  resources(:names) do
    collection do
      # --> Index
      get  :submitted
      get  :endorsed
      get  :draft
      get  :user
      get  :observing
      get  :linkout
      # --> User utilities
      get  :autocomplete
      get  :etymology_sandbox
      get  :syllabify
      # --> Curator utilities
      get  :unranked
      get  :unknown_proposal
    end
    member do
      # --> Display name
      get  :network
      get  :linkout
      get  :wiki
      get  :quality_checks
      # --> Edit name
      get  :edit_description
      get  :edit_type
      get  :edit_etymology
      get  :autofill_etymology
      get  :edit_notes
      get  :edit_rank
      get  :edit_links
      get  :edit_redirect
      get  :add_paratype_strain
      post :return
      post :validate
      post :endorse
      post :temporary_editable
      post :add_paratype_strain, action: :add_paratype_strain_commit
      # --> Edit user relationship to name
      post   :observe
      delete :unobserve
      # Legacy GET entry points (notification emails, bookmarks, crawlers).
      # They never write: they only redirect or ask for confirmation
      get  :observe,   action: :observe_legacy
      get  :unobserve, action: :unobserve_confirm
      post :claim
      post :unclaim
      post :demote
      get  :transfer_user
      post :transfer_user, action: :transfer_user_commit
      # --> Edit name relationships
      get  :edit_parent
      post :new_correspondence
      post :proposed_in, path: '/proposed_in/:publication_id'
      get  :corrigendum_in
      post :corrigendum
      post :emended_in, path: '/emended_in/:publication_id'
      post :assigned_in, path: '/assigned_in/:publication_id'
      post :not_validly_proposed_in,
           path: '/not_validly_proposed_in/:publication_id'
    end
    resources :pseudonyms
    resource(:history, only: :show, module: :names)
  end

  # Taxonomic placements
  resources(:placements, only: %i[create edit update destroy]) do
    post :prefer, on: :member
  end
  get '/placements/new/:name_id', controller: :placements, action: :new, as: :new_placement

  # Genomes
  resources(:genomes) do
    member do
      post  :update_external
      post  :recalculate_miga
      patch :update_accession
      get   :sample_map
    end
  end

  # Strains
  resources(:strains, only: %i[index show]) do
    member do
      get  :strain_info
      get  :link_genome
      post :link_genome_commit
      post :unlink_genome
    end
  end

  # Checks
  post 'check/:name_id(.:format)' => 'checks#update', as: :check

  # Register lists
  # --> Standard resources
  resources(:registers, param: :accession) do
    collection do
      get  :map
    end
    member do
      # --> Display
      get  :table
      get  :list
      get  :cite
      get  :certificate_image
      get  :sample_map
      get  :tree
      get  :reviewer_token
      post :reviewer_token, action: :reviewer_token_create
      delete :reviewer_token, action: :reviewer_token_delete
      # --> Register edit
      post :submit
      get  :return
      post :return, action: :return_commit
      post :endorse
      get  :notify
      post :notify, action: :notify_commit
      get  :prenotify
      post :prenotify, action: :prenotify_commit
      post :validate
      get  :editorial_checks
      get  :publish
      post :publish, action: :publish_commit
      patch :internal_notes
      post :nomenclature_review
      post :genomics_review
      get  :merge
      post :merge, action: :merge_commit
      get  :coauthors
      post :coauthors, action: :coauthors_commit
      get  :transfer_user
      post :transfer_user, action: :transfer_user_commit
      get  :post_validation_note
      post :post_validation_note, action: :post_validation_note_commit
      # --> Special curation pages
      get  :create_wikispecies_pages
      get  :curation_genomics
      post :snooze_curation
      post :recheck_pdf_files
      # --> Edit user relationship to register list
      post   :observe
      delete :unobserve
      # Legacy GET entry points (notification emails, bookmarks, crawlers).
      # They never write: they only redirect or ask for confirmation
      get :observe,   action: :observe_legacy
      get :unobserve, action: :unobserve_confirm
      # --> Edit register relationships
      post :new_correspondence
    end
    resource(:history, only: :show, module: :registers)
  end

  # Authors
  resources(:authors, concerns: :autocompletable)

  # Journals
  # Journal names routinely contain periods (e.g. "Cryptogamie. Algologie"),
  # which Rails' default segment matcher excludes to leave room for format
  # detection (":journal.json"), so it silently truncates them instead.
  # Journal names can also contain slashes. Constrain :journal to swallow
  # everything but a real trailing ".json"/".html", so literal punctuation
  # is matched as part of :journal while a format suffix is still recognized.
  resources(
    :journals, only: %i[index show], param: :journal,
    constraints: { journal: /.+?/, format: /json|html/ }
  )

  # Publications
  resources(:publications, concerns: :autocompletable) do
    resources(:contacts, only: %i[new create show index])
    member do
      get  :names
    end
  end
  get  'doi/:doi' => 'publications#show', as: :doi, doi: /.+/
  resources(:contacts, only: []) do
    collection do
      get  :user
    end
  end

  # Publication Names (n:m relationship)
  get  'publications/:id/link_name' => 'publication_names#link_name', as: :link_publication_name
  post 'publications/:id/link_name' => 'publication_names#link_name_commit', as: :link_publication_commit_name

  # Other resources
  resources(:subjects, concerns: :autocompletable)
  resources(:tutorials, :publication_names)
  resources(:correspondences, only: []) do
    collection do
      get  :template
    end
  end
  resources(:curations, only: %i[create update])

  # Reports
  get 'reports/genomes/:id', to: 'reports#genome', as: :reports_genome

  # General Application
  get  'link' => 'application#short_link'
  get  'link/:path(.:format)' => 'application#short_link'
  get  'set/list' => 'application#set_list', as: :set_list
  get  'search' => 'application#search', as: :search
end

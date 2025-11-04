Rails.application.routes.draw do
  resources :customers
  resources :certifications, only: [:new, :create, :destroy]
  root 'top#index'
  resources :treasures, only: [:index, :show, :create]

  # Kamal/Thruster のヘルスチェック ではdeploy する時必須
  get "up" => "rails/health#show", as: :rails_health_check
end
-- ============================================================
-- CF LEGEND SHOP - SUPABASE DATABASE SETUP
-- Chạy toàn bộ file này trong Supabase SQL Editor
-- ============================================================

-- 1. PROFILES (thông tin người dùng mở rộng)
create table public.profiles (
  id uuid references auth.users on delete cascade primary key,
  username text unique not null,
  display_name text not null,
  phone text,
  social text,
  telegram text,
  role text default 'user' check (role in ('user','gdtg','admin')),
  txn_count int default 0,
  sold_count int default 0,
  buy_count int default 0,
  rating numeric default 5.0,
  verified boolean default false,
  gdtg_info text,
  avatar_url text,
  created_at timestamptz default now()
);

-- 2. ACCOUNTS (acc game đăng bán)
create table public.accounts (
  id uuid default gen_random_uuid() primary key,
  seller_id uuid references public.profiles(id) on delete cascade,
  name text not null,
  server text not null,
  rank text not null,
  price bigint not null,
  guns int default 0,
  skins int default 0,
  highlights text,
  description text,
  status text default 'available' check (status in ('available','pending','sold')),
  views int default 0,
  created_at timestamptz default now()
);

-- 3. ACCOUNT IMAGES (ảnh riêng để dễ xóa)
create table public.account_images (
  id uuid default gen_random_uuid() primary key,
  account_id uuid references public.accounts(id) on delete cascade,
  url text not null,
  path text,
  created_at timestamptz default now()
);

-- 4. TRANSACTIONS
create table public.transactions (
  id uuid default gen_random_uuid() primary key,
  account_id uuid references public.accounts(id),
  buyer_id uuid references public.profiles(id),
  seller_id uuid references public.profiles(id),
  gdtg_id uuid references public.profiles(id),
  price bigint not null,
  acc_name text not null,
  status text default 'pending' check (status in ('pending','money_received','done','cancel')),
  created_at timestamptz default now(),
  updated_at timestamptz default now()
);

-- 5. CHATS
create table public.chats (
  id uuid default gen_random_uuid() primary key,
  transaction_id uuid references public.transactions(id) on delete cascade,
  account_id uuid references public.accounts(id),
  acc_name text,
  status text default 'pending',
  created_at timestamptz default now()
);

-- 6. CHAT PARTICIPANTS
create table public.chat_participants (
  chat_id uuid references public.chats(id) on delete cascade,
  user_id uuid references public.profiles(id) on delete cascade,
  primary key (chat_id, user_id)
);

-- 7. MESSAGES
create table public.messages (
  id uuid default gen_random_uuid() primary key,
  chat_id uuid references public.chats(id) on delete cascade,
  sender_id uuid references public.profiles(id),
  content text not null,
  msg_type text default 'text' check (msg_type in ('text','system')),
  created_at timestamptz default now()
);

-- 8. NOTIFICATIONS
create table public.notifications (
  id uuid default gen_random_uuid() primary key,
  user_id uuid references public.profiles(id) on delete cascade,
  content text not null,
  is_read boolean default false,
  created_at timestamptz default now()
);

-- ============================================================
-- STORAGE BUCKET cho ảnh acc
-- ============================================================
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('acc-images', 'acc-images', true, 5242880, array['image/jpeg','image/png','image/webp','image/gif'])
on conflict do nothing;

-- ============================================================
-- ROW LEVEL SECURITY
-- ============================================================
alter table public.profiles enable row level security;
alter table public.accounts enable row level security;
alter table public.account_images enable row level security;
alter table public.transactions enable row level security;
alter table public.chats enable row level security;
alter table public.chat_participants enable row level security;
alter table public.messages enable row level security;
alter table public.notifications enable row level security;

-- PROFILES policies
create policy "Profiles viewable by all" on public.profiles for select using (true);
create policy "Users update own profile" on public.profiles for update using (auth.uid() = id);
create policy "Insert own profile" on public.profiles for insert with check (auth.uid() = id);

-- ACCOUNTS policies
create policy "Accounts viewable by all" on public.accounts for select using (true);
create policy "Authenticated can insert" on public.accounts for insert with check (auth.uid() = seller_id);
create policy "Seller can update own" on public.accounts for update using (auth.uid() = seller_id);

-- ACCOUNT IMAGES policies
create policy "Images viewable by all" on public.account_images for select using (true);
create policy "Seller can insert images" on public.account_images for insert with check (
  auth.uid() = (select seller_id from public.accounts where id = account_id)
);
create policy "Seller can delete images" on public.account_images for delete using (
  auth.uid() = (select seller_id from public.accounts where id = account_id)
);

-- TRANSACTIONS policies
create policy "Txn visible to participants" on public.transactions for select using (
  auth.uid() = buyer_id or auth.uid() = seller_id or auth.uid() = gdtg_id
);
create policy "Buyer can create txn" on public.transactions for insert with check (auth.uid() = buyer_id);
create policy "Participants can update" on public.transactions for update using (
  auth.uid() = buyer_id or auth.uid() = seller_id or auth.uid() = gdtg_id
);

-- CHATS policies
create policy "Chat visible to participants" on public.chats for select using (
  exists (select 1 from public.chat_participants where chat_id = id and user_id = auth.uid())
);
create policy "Insert chats" on public.chats for insert with check (auth.uid() is not null);
create policy "Update chats" on public.chats for update using (auth.uid() is not null);

-- CHAT PARTICIPANTS policies
create policy "Participants viewable" on public.chat_participants for select using (true);
create policy "Insert participants" on public.chat_participants for insert with check (auth.uid() is not null);

-- MESSAGES policies
create policy "Messages visible to chat participants" on public.messages for select using (
  exists (select 1 from public.chat_participants where chat_id = messages.chat_id and user_id = auth.uid())
);
create policy "Participants can insert messages" on public.messages for insert with check (
  auth.uid() = sender_id or sender_id is null
);

-- NOTIFICATIONS policies
create policy "Users see own notifs" on public.notifications for select using (auth.uid() = user_id);
create policy "Insert notifs" on public.notifications for insert with check (auth.uid() is not null);
create policy "Users update own notifs" on public.notifications for update using (auth.uid() = user_id);

-- Storage policies
create policy "Public read acc-images" on storage.objects for select using (bucket_id = 'acc-images');
create policy "Authenticated upload" on storage.objects for insert with check (bucket_id = 'acc-images' and auth.uid() is not null);
create policy "Owner delete" on storage.objects for delete using (bucket_id = 'acc-images' and auth.uid()::text = (storage.foldername(name))[1]);

-- ============================================================
-- FUNCTION: Tự động xóa ảnh khi acc bị sold
-- ============================================================
create or replace function public.cleanup_sold_account()
returns trigger as $$
begin
  if new.status = 'sold' and old.status != 'sold' then
    delete from public.account_images where account_id = new.id;
    new.description = '';
    new.highlights = '';
  end if;
  return new;
end;
$$ language plpgsql security definer;

create trigger on_account_sold
  before update on public.accounts
  for each row execute function public.cleanup_sold_account();

-- ============================================================
-- FUNCTION: Tạo profile sau khi đăng ký
-- ============================================================
create or replace function public.handle_new_user()
returns trigger as $$
begin
  insert into public.profiles (id, username, display_name, phone)
  values (
    new.id,
    coalesce(new.raw_user_meta_data->>'username', split_part(new.email,'@',1)),
    coalesce(new.raw_user_meta_data->>'display_name', split_part(new.email,'@',1)),
    coalesce(new.raw_user_meta_data->>'phone', '')
  );
  return new;
end;
$$ language plpgsql security definer;

create trigger on_auth_user_created
  after insert on auth.users
  for each row execute function public.handle_new_user();

-- ============================================================
-- DEMO DATA: Tài khoản admin (sau khi tạo xong hãy đăng ký
-- tài khoản với email admin@cfl.com rồi chạy lệnh này
-- để nâng lên admin)
-- ============================================================
-- UPDATE public.profiles SET role = 'admin' WHERE username = 'admin';

-- ============================================================
-- REALTIME: Bật realtime cho messages và notifications
-- ============================================================
alter publication supabase_realtime add table public.messages;
alter publication supabase_realtime add table public.notifications;
alter publication supabase_realtime add table public.accounts;

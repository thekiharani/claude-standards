-- A schema that follows every checkable rule. It must produce zero failures, because a checker
-- that cries wolf on a correct schema is one somebody adds --skip to within a week.

-- A user-defined type that is not an enum, as extensions such as pgvector add, must not read as one.
create type geo_point as (latitude double precision, longitude double precision);

create table workspaces (
    id uuid primary key default uuidv7(),
    name varchar(128) not null,
    location geo_point,
    deleted_at timestamptz
);

create table users (
    id uuid primary key default uuidv7(),
    workspace_id uuid not null references workspaces (id) on delete cascade,
    email varchar(128) not null,
    full_name varchar(128) not null,
    joined_on date,
    last_seen_at timestamptz,
    deleted_at timestamptz,
    constraint users_tenant_unique unique (workspace_id, id)
);

create table accounts (
    id uuid primary key default uuidv7(),
    workspace_id uuid not null references workspaces (id) on delete cascade,
    owner_id uuid,
    name varchar(128) not null,
    metadata jsonb not null default '{}',
    balance_minor bigint not null default 0,
    currency varchar(3) not null default 'KES',
    deleted_at timestamptz,
    constraint accounts_owner_tenant_fk
        foreign key (workspace_id, owner_id) references users (workspace_id, id),
    constraint accounts_balance_minor_bounds
        check (balance_minor <= 9000000000000000 and balance_minor >= -9000000000000000)
);

create table audit_logs (
    id uuid primary key default uuidv7(),
    workspace_id uuid not null references workspaces (id) on delete cascade,
    actor_id uuid,
    action varchar(128) not null,
    created_at timestamptz not null default now(),
    constraint audit_logs_actor_tenant_fk
        foreign key (workspace_id, actor_id) references users (workspace_id, id)
);

-- T6: a parent carries unique (tenant, id) so a child can re-declare its key as a composite,
-- which makes a cross-tenant reference unrepresentable rather than merely prevented by policy.
alter table accounts add constraint accounts_tenant_unique unique (workspace_id, id);

-- U1 and K3: a total unique key containing id, so a line can pin its currency to its account's.
alter table accounts add constraint accounts_tenant_currency_unique unique (workspace_id, id, currency);

create table account_lines (
    id uuid primary key default uuidv7(),
    workspace_id uuid not null references workspaces (id) on delete cascade,
    account_id uuid not null,
    amount_minor bigint not null,
    currency varchar(3) not null,
    constraint account_lines_account_tenant_fk
        foreign key (workspace_id, account_id, currency) references accounts (workspace_id, id, currency)
        on delete cascade on update cascade,
    constraint account_lines_amount_minor_bounds check (amount_minor between 0 and 1000000000000000)
);

-- K4: a key into a unique key other than id is named for the column it carries.
create table seats (
    id uuid primary key default uuidv7(),
    workspace_id uuid not null references workspaces (id) on delete cascade,
    user_id uuid not null,
    constraint seats_user_tenant_fk foreign key (workspace_id, user_id) references users (workspace_id, id),
    constraint seats_workspace_id_user_id_unique unique (workspace_id, user_id)
);

create table seat_badges (
    id uuid primary key default uuidv7(),
    workspace_id uuid not null references workspaces (id) on delete cascade,
    user_id uuid not null,
    label varchar(64) not null,
    constraint seat_badges_user_tenant_fk foreign key (workspace_id, user_id) references seats (workspace_id, user_id)
);

create table account_notes (
    id uuid primary key default uuidv7(),
    workspace_id uuid not null references workspaces (id) on delete cascade,
    account_id uuid not null,
    body text,
    constraint account_notes_account_tenant_fk
        foreign key (workspace_id, account_id) references accounts (workspace_id, id)
        on delete cascade
);

-- T7 and G7: every index leads with the tenant column, which also covers the foreign keys.
create index users_workspace_idx on users (workspace_id, id);
create index accounts_workspace_idx on accounts (workspace_id, id);
create index accounts_owner_idx on accounts (workspace_id, owner_id);
create index audit_logs_workspace_idx on audit_logs (workspace_id, id);
create index audit_logs_actor_idx on audit_logs (workspace_id, actor_id);
create index account_notes_workspace_idx on account_notes (workspace_id, account_id);
create index users_tenant_idx on users (workspace_id, email);
create index account_lines_account_idx on account_lines (workspace_id, account_id);
create index seat_badges_user_idx on seat_badges (workspace_id, user_id);

-- U1: unique on a soft-deleted table, scoped so a deleted row releases the key.
create unique index users_email_unique on users (workspace_id, email) where deleted_at is null;

-- L/B: append-only enforced where it counts, not by convention.
create function reject_mutation() returns trigger as $$
begin
    raise exception 'Table % is append-only', tg_table_name using errcode = 'restrict_violation';
end;
$$ language plpgsql;

create trigger audit_logs_append_only
    before update or delete on audit_logs
    for each row execute function reject_mutation();

-- T3: enabled and forced, or the owner is exempt.
do $$
declare t text;
begin
    foreach t in array array['workspaces', 'users', 'accounts', 'audit_logs', 'account_notes',
                                'account_lines', 'seats', 'seat_badges'] loop
        execute format('alter table %I enable row level security', t);
        execute format('alter table %I force row level security', t);
    end loop;
end $$;

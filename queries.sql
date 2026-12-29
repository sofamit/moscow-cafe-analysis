-- Анализ заведений Москвы: PostgreSQL + PostGIS
-- Исходные данные: raw_data.sales, raw_data.menu, cafe.districts

-- =========================================
-- 1. Создание и заполнение таблиц
-- =========================================
create type cafe.restaurant_type as enum
('coffee_shop', 'restaurant', 'bar', 'pizzeria');

create table cafe.restaurants (
    restaurant_uuid uuid primary key default gen_random_uuid(),
    cafe_name varchar(50),
    cafe_geom geometry,
    cafe_type cafe.restaurant_type,
    cafe_menu jsonb
);

insert into cafe.restaurants (cafe_name, cafe_geom, cafe_type, cafe_menu)
select rds.cafe_name,
       st_setsrid(st_makepoint(rds.longitude, rds.latitude), 4326),
       rds.type::cafe.restaurant_type,
       rdm.menu
from raw_data.sales rds
left join raw_data.menu rdm using (cafe_name)
group by rds.cafe_name, rds.longitude, rds.latitude, rds.type, rdm.menu;

create table cafe.managers (
    manager_uuid uuid primary key default gen_random_uuid(),
    manager_name varchar(50),
    manager_phone varchar(50)
);

insert into cafe.managers (manager_name, manager_phone)
select manager, manager_phone
from raw_data.sales
group by manager, manager_phone;

create table cafe.restaurant_manager_work_dates (
    restaurant_uuid uuid references cafe.restaurants (restaurant_uuid),
    manager_uuid uuid references cafe.managers (manager_uuid),
    start_date date,
    end_date date,
    primary key (restaurant_uuid, manager_uuid)
);

insert into cafe.restaurant_manager_work_dates
    (restaurant_uuid, manager_uuid, start_date, end_date)
select cr.restaurant_uuid, cm.manager_uuid,
       min(rds.report_date), max(rds.report_date)
from raw_data.sales rds
join cafe.managers cm using (manager_phone)
join cafe.restaurants cr using (cafe_name)
group by cr.restaurant_uuid, cm.manager_uuid;

create table cafe.sales (
    restaurant_uuid uuid references cafe.restaurants (restaurant_uuid),
    sale_date date,
    avg_check numeric(6,2),
    primary key (restaurant_uuid, sale_date)
);

insert into cafe.sales (restaurant_uuid, sale_date, avg_check)
select cr.restaurant_uuid, rds.report_date, rds.avg_check
from raw_data.sales rds
join cafe.restaurants cr using (cafe_name);

-- =========================================
-- 2. Представления для дашборда Power BI
-- =========================================

-- Топ-3 заведения каждого типа по среднему чеку
create or replace view cafe.top_cafe_names as
with avg_checks as (
    select cr.cafe_name, cr.cafe_type, avg(cs.avg_check) as avg_check
    from cafe.sales cs
    join cafe.restaurants cr using (restaurant_uuid)
    group by cr.cafe_name, cr.cafe_type
),
ranked as (
    select cafe_name, cafe_type, avg_check,
           row_number() over (partition by cafe_type
                              order by avg_check desc) as numb
    from avg_checks
)
select cafe_name, cafe_type, round(avg_check, 2) as avg_check, numb
from ranked
where numb <= 3;

-- Средний чек по годам и изменение к прошлому году, %
create or replace view cafe.avg_check_by_year as
with yearly as (
    select extract(year from cs.sale_date)::int as year,
           cr.cafe_name, cr.cafe_type,
           round(avg(cs.avg_check), 2) as avg_check
    from cafe.sales cs
    join cafe.restaurants cr using (restaurant_uuid)
    group by 1, 2, 3
),
with_prev as (
    select *,
           lag(avg_check) over (partition by cafe_name
                                order by year) as prev_avg_check
    from yearly
)
select *,
       round((avg_check - prev_avg_check)
             / prev_avg_check * 100, 2) as change_pct
from with_prev;

-- Координаты и районы заведений для карты
create or replace view cafe.cafe_info as
select r.restaurant_uuid, r.cafe_name, r.cafe_type::text as cafe_type,
       st_y(r.cafe_geom) as latitude,
       st_x(r.cafe_geom) as longitude,
       d.district_name
from cafe.restaurants r
left join cafe.districts d
  on st_within(r.cafe_geom, d.district_geom);

-- =========================================
-- 3. Дополнительные запросы
-- =========================================

-- Топ-3 заведения по числу сменившихся менеджеров
select cafe_name, count(distinct manager_uuid) as manager_count
from cafe.restaurants
join cafe.restaurant_manager_work_dates using (restaurant_uuid)
group by cafe_name
order by manager_count desc
limit 3;

-- Количество видов пиццы в меню пиццерий (JSONB)
select cafe_name, count(*) as pizza_count
from cafe.restaurants, jsonb_each_text(cafe_menu -> 'Пицца')
where cafe_type = 'pizzeria'
group by cafe_name
order by pizza_count desc;

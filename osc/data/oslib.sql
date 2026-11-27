select strftime('%Y-%m-%d %H:%M:%S', deal_time_msc / 1000, 'unixepoch') hora,
       m.*
from mm_deals m order by m.deal_time_msc desc;

select * from mm_deals m where m.fee != 0 or m.commission != 0;
select * from mm_deals m where m.volume > 1;

select d.session_id, count(*) qtd, sum(d.profit)
from mm_deals d
group by d.session_id
order by d.session_id desc;

select * from mm_sessions;

-- performance no decorrer do tempo
with param as (select 2.5 tarifaDol, 2.5 pedagioDol, 0.5 tarifaWin, 0.5 pedagioWin), -- meio pedagio
-- with param as (select 2.4 tarifaDol, 0   pedagioDol, 0.5 tarifaWin, 0   pedagioWin), -- sem pedagio
-- with param as (select 2.4 tarifaDol, 5   pedagioDol, 0.5 tarifaWin, 1   pedagioWin), -- um pedagio
     deals as (select d.symbol,
--     date(deal_time_msc / 1000, 'unixepoch') hora,
                      strftime('%Y-%m-%d %H:00', deal_time_msc / 1000, 'unixepoch') hora,
--                    strftime(
--                            '%Y-%m-%d %H:%M',
--                            (d.deal_time_msc / 1800000) * 1800,
--                            'unixepoch'
--                    ) AS hora,
                      d.volume,
                      d.entry_type,
                      d.profit,
                      case when d.symbol like 'WDO%' then p.tarifaDol
                           when d.symbol like 'WIN'  then p.tarifaWin
                           else (d.fee + d.commission)*2 end tarifa,
                      case when d.symbol like 'WDO%' then p.pedagioDol
                           when d.symbol like 'WIN%' then p.pedagioWin
                          else 0 end pedagio
                 from mm_deals d, param p),
     resumo as (select d.symbol,
                       hora,
                       sum(d.volume)                       vol    ,
                       round(sum(d.volume * d.tarifa  ),0) tarifa ,
                       round(sum(d.volume * d.pedagio ),0) pedagio,
                       sum(profit)                         profit ,
                       round(sum( d.profit            -
                                  d.volume * d.tarifa -
                                  d.volume * d.pedagio  ), 0) final
                  from deals d
                 where d.entry_type = 1
                 group by d.symbol, hora
                 order by d.symbol, hora)
select r.*, round(r.final/r.vol, 2) final_por_contrato
from resumo r
--  order by final_por_contrato desc, hora
;
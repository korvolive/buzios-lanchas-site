\set ON_ERROR_STOP 0
insert into pedidos (lancha,data,horario) values ('midas','2027-03-10','manha');  -- id 1 Pix aberto
insert into pagamentos_asaas (pedido) values (1);
insert into pedidos (lancha,data,horario) values ('midas','2027-03-10','tarde');  -- id 2 sem cobrança
insert into pedidos (lancha,data,horario) values ('vem-verao','2027-03-10','dia'); -- id 3 QR estático
insert into pix_estatico values (3,'qr123',null);
select 'antes' t, vaga_tomada(1) p1, (select count(*) from cobrancas_vaga_tomada(null)) lista;
insert into bloqueios (lancha,data,horario) values ('midas','2027-03-10','tarde');
select 'tarde marcada' t, vaga_tomada(1) p1, vaga_tomada(2) p2, (select count(*) from net.http_request_queue) chamadas;
insert into bloqueios (lancha,data,horario) values ('midas','2027-03-10','manha');
select 'manha marcada' t, vaga_tomada(1) p1, (select string_agg(pedido::text,',') from cobrancas_vaga_tomada('midas')) lista, (select count(*) from net.http_request_queue) chamadas, (select body from net.http_request_queue order by id desc limit 1) corpo;
insert into bloqueios (lancha,data,horario) values ('midas','2027-03-10','dia');
insert into bloqueios (lancha,data,horario) values ('midas','2027-03-10','manha') on conflict (lancha,data,horario) do nothing;
insert into bloqueios (lancha,data,horario) values ('midas','2027-03-10','noite');
update bloqueios set horario='dia' where lancha='midas' and horario='manha';
update bloqueios set criado_em=now() where lancha='midas' and horario='manha';
insert into bloqueios (lancha,data,horario,revenda) values ('midas','2027-03-11','dia',now());
insert into bloqueios (lancha,data,horario) values ('midas','2027-03-11','manha');
insert into manutencoes (lancha,de,ate) values ('vem-verao','2027-03-09','2027-03-12');
select 'manutencao' t, vaga_tomada(3) p3, (select string_agg(pedido::text,',') from cobrancas_vaga_tomada(null)) lista, (select count(*) from net.http_request_queue) chamadas;
update pedidos set status='aprovado' where id=1;
select 'p1 aprovado sai da lista' t, (select string_agg(pedido::text,',') from cobrancas_vaga_tomada(null)) lista;
select lancha,data,horario,revenda is not null rev from bloqueios order by id;

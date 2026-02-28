SET SERVEROUTPUT ON;

/* Hotel "LA ÚLTIMA OPORTUNIDAD" */
/* Caso 1: TRIGGER (insert/update/delete) en CONSUMO */
CREATE OR REPLACE TRIGGER trg_consumo_total
AFTER INSERT OR UPDATE OR DELETE ON consumo
FOR EACH ROW
DECLARE
  v_delta               NUMBER := 0;
  v_id_huesped          NUMBER;
BEGIN
  /* Identificar huésped afectado */
  v_id_huesped := NVL(:NEW.id_huesped, :OLD.id_huesped);
  
  /* Calcular delta según evento */
  IF INSERTING THEN
    v_delta := NVL(:NEW.monto, 0);
  ELSIF UPDATING THEN
    v_delta := NVL(:NEW.monto, 0) - NVL(:OLD.monto, 0);
  ELSIF DELETING THEN
    v_delta := - NVL(:OLD.monto, 0);
  END IF;
  
  /* Ajustar el total del huésped */
  UPDATE total_consumos
     SET monto_consumos = NVL(monto_consumos, 0) + v_delta
   WHERE id_huesped = v_id_huesped;
   
  /* Si no existe fila, se crea (para INSERT principalmente) */
  IF SQL%ROWCOUNT = 0 THEN
    INSERT INTO total_consumos (id_huesped, monto_consumos)
    VALUES (v_id_huesped, GREATEST(v_delta, 0));
  END IF;
  
  /* Evitar montos negativos por consistencia */
  UPDATE total_consumos
     SET monto_consumos = 0
   WHERE id_huesped = v_id_huesped
     AND monto_consumos < 0;
     
END;
/
SHOW ERRORS;

/* Bloque de prueba:
   - INSERT: huésped 340006, reserva 1587, monto 150
   - DELETE: consumo 11473
   - UPDATE: consumo 10688 a monto 95 */
   
DECLARE
  v_new_id consumo.id_consumo%TYPE;
BEGIN
  SELECT NVL(MAX(id_consumo), 0) + 1
    INTO v_new_id
    FROM consumo;
    
  INSERT INTO consumo (id_consumo, id_reserva, id_huesped, monto)
  VALUES (v_new_id, 1587, 340006, 150);
  
  DELETE FROM consumo
   WHERE id_consumo = 11473;
   
  UPDATE consumo
     SET monto = 95
   WHERE id_consumo = 10688;
   
  COMMIT;
  
  DBMS_OUTPUT.PUT_LINE('CASO 1 OK. Insert realizado con ID_CONSUMO=' || v_new_id);
END;
/

/* Verificación: */
SELECT * FROM total_consumos WHERE id_huesped IN (340003,340004,340006,340008,340009) ORDER BY id_huesped;
SELECT * FROM consumo WHERE id_huesped IN (340003,340004,340006,340008,340009) ORDER BY id_consumo;

/* /////////////////////////////////////////////////////////////////////////////////////////////////////// */

/* Caso 2: PACKAGE, FUNCTION, PROCEDURE */
/* 1. PACKAGE */
CREATE OR REPLACE PACKAGE pkg_cobranza AS
  g_tours_usd NUMBER;
  FUNCTION fn_tours_usd(p_id_huesped IN NUMBER) RETURN NUMBER;
END pkg_cobranza;
/

CREATE OR REPLACE PACKAGE BODY pkg_cobranza AS
  FUNCTION fn_tours_usd(p_id_huesped IN NUMBER) RETURN NUMBER IS
    v_total NUMBER := 0;
  BEGIN
    SELECT NVL(SUM(t.valor_tour * NVL(ht.num_personas, 1)), 0)
      INTO v_total
      FROM huesped_tour ht
     INNER JOIN tour t ON t.id_tour = ht.id_tour
     WHERE ht.id_huesped = p_id_huesped;
     
    g_tours_usd := v_total;
    RETURN v_total;
    
  EXCEPTION
    WHEN OTHERS THEN
      g_tours_usd := 0;
      RETURN 0;
  END fn_tours_usd;
END pkg_cobranza;
/
SHOW ERRORS;

CREATE OR REPLACE PROCEDURE pr_log_error(
  p_nomsubprograma IN reg_errores.nomsubprograma%TYPE,
  p_msg_error      IN reg_errores.msg_error%TYPE
)
IS
  PRAGMA AUTONOMOUS_TRANSACTION;
BEGIN
  INSERT INTO reg_errores (id_error, nomsubprograma, msg_error)
  VALUES (sq_error.NEXTVAL, p_nomsubprograma, SUBSTR(p_msg_error, 1, 300));

  COMMIT;
END;
/
SHOW ERRORS;

/* 2. FUNCTION: AGENCIA
      Si no hay datos, arroja ORA-01403, se registra y retorna "NO REGISTRA AGENCIA" */
CREATE OR REPLACE FUNCTION fn_agencia_huesped(p_id_huesped IN NUMBER)
RETURN VARCHAR2
IS
  v_agencia agencia.nom_agencia%TYPE;
BEGIN
  SELECT a.nom_agencia
    INTO v_agencia
    FROM huesped h
    JOIN agencia a ON a.id_agencia = h.id_agencia
   WHERE h.id_huesped = p_id_huesped;

  RETURN v_agencia;

EXCEPTION
  WHEN NO_DATA_FOUND THEN
    pr_log_error(
      'Error en la función FN_AGENCIA al recuperar la agencia del huesped con id ' || TO_CHAR(p_id_huesped),
      SQLERRM
    );
    RETURN 'NO REGISTRA AGENCIA';

  WHEN OTHERS THEN
    pr_log_error(
      'Error en la función FN_AGENCIA al recuperar la agencia del huesped con id ' || TO_CHAR(p_id_huesped),
      SQLERRM
    );
    RETURN 'NO REGISTRA AGENCIA';
END;
/
SHOW ERRORS;

/* 3. FUNCTION: CONSUMOS
      Si no hay datos en TOTAL_CONSUMOS, arroja ORA-01403, se registra y retorna 0 */
CREATE OR REPLACE FUNCTION fn_consumos_usd(p_id_huesped IN NUMBER)
RETURN NUMBER
IS
  v_consumos total_consumos.monto_consumos%TYPE;
BEGIN
  SELECT monto_consumos
    INTO v_consumos
    FROM total_consumos
   WHERE id_huesped = p_id_huesped;

  RETURN NVL(v_consumos, 0);

EXCEPTION
  WHEN NO_DATA_FOUND THEN
    pr_log_error(
      'Error en la función FN_CONSUMOS al recuperar los consumos del cliente con Id ' || TO_CHAR(p_id_huesped),
      SQLERRM
    );
    RETURN 0;

  WHEN OTHERS THEN
    pr_log_error(
      'Error en la función FN_CONSUMOS al recuperar los consumos del cliente con Id ' || TO_CHAR(p_id_huesped),
      SQLERRM
    );
    RETURN 0;
END;
/
SHOW ERRORS;

CREATE OR REPLACE FUNCTION fn_personas_reserva(p_id_reserva IN NUMBER)
RETURN NUMBER
IS
  v_personas NUMBER;
BEGIN
  SELECT NVL(SUM(
           CASE hab.tipo_habitacion
             WHEN 'S' THEN 1
             WHEN 'D' THEN 2
             WHEN 'T' THEN 3
             WHEN 'C' THEN 4
             ELSE 1
           END
         ), 1)
    INTO v_personas
    FROM detalle_reserva dr
    JOIN habitacion hab ON hab.id_habitacion = dr.id_habitacion
   WHERE dr.id_reserva = p_id_reserva;

  RETURN v_personas;
EXCEPTION
  WHEN OTHERS THEN
    RETURN 1;
END;
/
SHOW ERRORS;

/* 4. PROCEDURE:
      - Limpia DETALLE_DIARIO_HUESPEDES y REG_ERRORES
      - Procesa huéspedes que salen el día p_fecha_proceso
      - TC p_tipo_cambio (Por ejemplo: 915) */
CREATE OR REPLACE PROCEDURE pr_generar_detalle_diario(
  p_fecha_proceso IN DATE,
  p_tipo_cambio   IN NUMBER
)
IS
  CURSOR c_salidas IS
    SELECT r.id_huesped,
           r.id_reserva,
           r.estadia,
           h.appat_huesped || ' ' || h.apmat_huesped || ', ' || h.nom_huesped AS nombre
      FROM reserva r
      INNER JOIN huesped h ON h.id_huesped = r.id_huesped
     WHERE TRUNC(r.ingreso + r.estadia) = TRUNC(p_fecha_proceso);

  v_agencia VARCHAR2(40);

  v_aloj_usd            NUMBER := 0;
  v_consumos_usd        NUMBER := 0;
  v_tours_usd           NUMBER := 0;

  v_personas            NUMBER := 1;
  v_valor_persona_usd   NUMBER := 0;

  v_subtotal_usd        NUMBER := 0;
  v_desc_consumos_usd   NUMBER := 0;
  v_desc_agencia_usd    NUMBER := 0;
  v_total_usd           NUMBER := 0;

  v_pct_tramo           NUMBER := 0;
BEGIN
  /* Limpieza para re-ejecutar sin duplicar */
  DELETE FROM detalle_diario_huespedes;
  DELETE FROM reg_errores;
  COMMIT;

  FOR rec IN c_salidas LOOP

    /* Agencia (si no existe, registra error y retorna "NO REGISTRA AGENCIA") */
    v_agencia := fn_agencia_huesped(rec.id_huesped);

    /* Alojamiento USD: (habitación + minibar) * estadía */
    SELECT NVL(SUM((hab.valor_habitacion + hab.valor_minibar) * rec.estadia), 0)
      INTO v_aloj_usd
      FROM detalle_reserva dr
      INNER JOIN habitacion hab ON hab.id_habitacion = dr.id_habitacion
     WHERE dr.id_reserva = rec.id_reserva;

    v_consumos_usd := fn_consumos_usd(rec.id_huesped);
    v_tours_usd    := pkg_cobranza.fn_tours_usd(rec.id_huesped);

    v_personas := fn_personas_reserva(rec.id_reserva);
    v_valor_persona_usd := (35000 * v_personas) / p_tipo_cambio;

    v_subtotal_usd := v_aloj_usd + v_consumos_usd + v_valor_persona_usd;

    /* Descuento por tramos (se obtiene con consumos USD) */
    BEGIN
      SELECT pct
        INTO v_pct_tramo
        FROM tramos_consumos
       WHERE v_consumos_usd BETWEEN vmin_tramo AND vmax_tramo;
    EXCEPTION
      WHEN NO_DATA_FOUND THEN
        v_pct_tramo := 0;
    END;

    v_desc_consumos_usd := v_consumos_usd * v_pct_tramo;

    /* Descuento agencia (Figura 3): solo VIAJES ALBERTI => 12% del subtotal en pesos */
    IF TRIM(UPPER(v_agencia)) = 'VIAJES ALBERTI' THEN
      v_desc_agencia_usd := v_subtotal_usd * 0.12;
    ELSE
      v_desc_agencia_usd := 0;
    END IF;

    v_total_usd := v_subtotal_usd - v_desc_consumos_usd - v_desc_agencia_usd;

    /* INSERT con TODAS las columnas reales (incluye TOURS, NOT NULL) */
    INSERT INTO detalle_diario_huespedes
      (id_huesped, nombre, agencia,
       alojamiento, consumos, tours,
       subtotal_pago, descuento_consumos, descuentos_agencia, total)
    VALUES
      (rec.id_huesped, rec.nombre, v_agencia,
       ROUND(v_aloj_usd * p_tipo_cambio),
       ROUND(v_consumos_usd * p_tipo_cambio),
       ROUND(v_tours_usd * p_tipo_cambio),
       ROUND(v_subtotal_usd * p_tipo_cambio),
       ROUND(v_desc_consumos_usd * p_tipo_cambio),
       ROUND(v_desc_agencia_usd * p_tipo_cambio),
       ROUND(v_total_usd * p_tipo_cambio));
  END LOOP;

  COMMIT;
END;
/
SHOW ERRORS;

/* Ejecución:
   Fecha proceso: 18/08/2021
   Tipo cambio: 915 */
BEGIN
  pr_generar_detalle_diario(DATE '2021-08-18', 915);
END;
/

/* Validación: */
SELECT * FROM detalle_diario_huespedes ORDER BY id_huesped;
SELECT * FROM reg_errores ORDER BY id_error;

DROP FUNCTION fn_agencia_huesped;
DROP FUNCTION fn_consumos_usd;
/